#!/usr/bin/env python3
"""Read the Music feed linked from the signed-in YouTube Home page."""

import json
import re
import sys
from urllib.parse import urlencode

from yt_dlp import YoutubeDL, parse_options
from yt_dlp.utils import DownloadError, ExtractorError, traverse_obj


HOME_URL = "https://www.youtube.com/"
FEED_ID = "YouTube Music feed"
RESPONSE_ACTIONS = (
    "onResponseReceivedActions", "onResponseReceivedEndpoints", "onResponseReceivedCommands",
)
VIDEO_ID = re.compile(r"[A-Za-z0-9_-]{11}")


def renderers(data, names):
    """Yield matching renderer values in display order."""
    if isinstance(data, dict):
        for key, value in data.items():
            if key in names and isinstance(value, dict):
                yield key, value
            else:
                yield from renderers(value, names)
    elif isinstance(data, list):
        for item in data:
            yield from renderers(item, names)


def browse_query(ie, command):
    for kind, endpoint in renderers(command, ("browseEndpoint", "continuationCommand")):
        if kind == "browseEndpoint" and endpoint.get("browseId"):
            return {key: endpoint[key] for key in ("browseId", "params") if key in endpoint}
        if kind == "continuationCommand" and endpoint.get("token"):
            return ie._extract_continuation_ep_data(command) or {"continuation": endpoint["token"]}
    return None


def music_navigation(ie, home):
    # YouTube serves both Home topic chips and a newer tabbed header.
    headers = [home.get("header")]
    for _, tab in renderers(home.get("contents"), ("tabRenderer",)):
        if tab.get("selected"):
            headers.extend(
                section.get("header") for section in tab.get("content", {}).values()
                if isinstance(section, dict)
            )
    for _, item in renderers([*headers, home.get("contents")], (
        "chipCloudChipRenderer", "chipViewModel", "tabRenderer",
        "tabViewModel", "feedTabViewModel", "listItemViewModel",
    )):
        text = item.get("text") or item.get("title")
        if isinstance(text, dict):
            text = text.get("content") or ie._get_text(text)
        if not isinstance(text, str) or text.strip().casefold() not in ("music", "musik"):
            continue
        if item.get("selected") or item.get("isSelected"):
            return home, None
        command = (
            item.get("navigationEndpoint") or item.get("endpoint") or item.get("tapCommand")
            or traverse_obj(item, ("rendererContext", "commandContext", "onTap", "innertubeCommand"))
        )
        if query := browse_query(ie, command):
            return None, query
    return None, None


def feed_sections(response):
    tabs = traverse_obj(response, (
        "contents", ("twoColumnBrowseResultsRenderer", "singleColumnBrowseResultsRenderer"),
        "tabs", ..., "tabRenderer", {dict},
    ))
    for tab in tabs:
        if tab.get("selected"):
            return list(tab.get("content", {}).values())

    sections = traverse_obj(response, (
        RESPONSE_ACTIONS, ..., ("reloadContinuationItemsCommand", "appendContinuationItemsAction"),
        "continuationItems", {list},
    ))
    if sections:
        return [{"contents": items} for items in sections]
    return list(response.get("continuationContents", response.get("contents", {})).values())


def cover_url(ie, card, entry):
    # Playlist and station artwork can use a different renderer from video thumbnails.
    thumbnails = (
        entry.get("thumbnails")
        or ie._extract_thumbnails(card, "thumbnail", (
            "thumbnailRenderer", ("playlistVideoThumbnailRenderer", "playlistCustomThumbnailRenderer"), "thumbnail",
        ))
        or ie._extract_thumbnails(card, ("thumbnails", ...), ())
        or ie._extract_thumbnails(card, (
            "contentImage", (None, ("collectionThumbnailViewModel", "primaryThumbnail")),
            "thumbnailViewModel", "image",
        ), final_key="sources")
    )
    url = thumbnails[-1]["url"] if thumbnails else ""
    return "https:" + url if url.startswith("//") else url


def feed_entries(ie, sections):
    for kind, card in renderers(sections, (
        "videoRenderer", "playlistRenderer", "lockupViewModel", "shortsLockupViewModel", "reelItemRenderer",
    )):
        renderer = card
        if kind == "lockupViewModel" and card.get("contentType") in (
            "LOCKUP_CONTENT_TYPE_ALBUM", "LOCKUP_CONTENT_TYPE_STATION",
        ):
            renderer = {**card, "contentType": "LOCKUP_CONTENT_TYPE_PLAYLIST"}
        for entry in ie._rich_entries({"content": {kind: renderer}}):
            if not entry or not entry.get("id") or not entry.get("url"):
                continue
            url = entry["url"]
            video_id = entry["id"] if VIDEO_ID.fullmatch(entry["id"]) else ""
            if "/playlist?" in url:
                # Preserve the starting track when YouTube opens a Mix through watch.
                watch = traverse_obj(card, (
                    "rendererContext", "commandContext", "onTap", "innertubeCommand", "watchEndpoint",
                ), ("navigationEndpoint", "watchEndpoint"), expected_type=dict, default={})
                if watch.get("videoId") and watch.get("playlistId"):
                    url = HOME_URL + "watch?" + urlencode({"v": watch["videoId"], "list": watch["playlistId"]})
                first_video = traverse_obj(card, ("videos", 0, "childVideoRenderer", "videoId", {str}))
                mix_seed = entry["id"][2:] if entry["id"].startswith("RD") else ""
                video_id = next((
                    candidate for candidate in (watch.get("videoId"), first_video, mix_seed)
                    if isinstance(candidate, str) and VIDEO_ID.fullmatch(candidate)
                ), "")
            yield {
                "id": entry["id"],
                "url": url,
                "title": entry.get("title") or "",
                "channel": entry.get("channel") or entry.get("uploader") or "",
                "thumbnail": cover_url(ie, card, entry),
                "thumbnailVideoId": video_id,
            }


def load_music(ie, limit):
    ie.initialize()
    if not ie.is_authenticated:
        return 2, []

    webpage, home = ie._extract_webpage(HOME_URL, FEED_ID)
    if not ie.is_authenticated or traverse_obj(home, (
        "responseContext", "mainAppWebResponseContext", "loggedOut",
    )) is True:
        return 2, []

    page, query = music_navigation(ie, home)
    if page is None and not query:
        return 3, []

    ytcfg = ie.extract_ytcfg(FEED_ID, webpage)
    visitor_data = ie._extract_visitor_data(home, ytcfg)
    seen_queries = set()
    results = {}
    # The launcher has a bounded grid. Limit requests even if YouTube returns empty pages.
    for _ in range(5):
        if query:
            query_key = json.dumps(query, sort_keys=True)
            if query_key in seen_queries:
                break
            seen_queries.add(query_key)
            page = ie._extract_response(
                item_id=FEED_ID, query=query, ytcfg=ytcfg,
                headers=ie.generate_api_headers(ytcfg=ytcfg, visitor_data=visitor_data),
                check_get_keys=("contents", "continuationContents", *RESPONSE_ACTIONS),
                fatal=not results,
            )
            if not page:
                break
            if not ie.is_authenticated or traverse_obj(page, (
                "responseContext", "mainAppWebResponseContext", "loggedOut",
            )) is True:
                return 2, []
            visitor_data = ie._extract_visitor_data(page) or visitor_data

        sections = feed_sections(page)
        for entry in feed_entries(ie, sections):
            results.setdefault(entry["id"], entry)
            if len(results) >= limit:
                return 0, list(results.values())
        query = next((token for section in sections if (token := ie._extract_continuation(section))), None)
        if not query:
            break
    return 0, list(results.values())


def main(browser, limit):
    if not browser:
        return 2
    options = parse_options([
        "--ignore-config", "--quiet", "--no-warnings", "--socket-timeout", "15",
        "--retries", "1", "--cookies-from-browser", browser,
    ]).ydl_opts
    try:
        with YoutubeDL(options) as ydl:
            status, results = load_music(ydl.get_info_extractor("YoutubeTab"), int(limit))
    except (DownloadError, ExtractorError):
        return 1
    if status == 0:
        print(json.dumps({"results": results}))
    return status


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
