#!/usr/bin/env python3
"""Helpers for the Sparkle appcast, standard library only.

  appcast-tool.py notes IN OUT       release notes (Markdown or HTML) to an HTML fragment Sparkle embeds
  appcast-tool.py validate FILE [--archive PATH] [--url-prefix URL] [--require-channel NAME]
                                     checks the appcast against what Sparkle needs; exit 1 on any problem
"""
import argparse
import base64
import binascii
import email.utils
import html
import os
import re
import sys
import xml.etree.ElementTree as ET
from urllib.parse import urlparse

SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"


def markdown_to_html(text):
    """Headings, bullet lists and paragraphs. Everything is escaped, so notes cannot inject markup."""
    out, in_list, paragraph = [], False, []

    def flush():
        if paragraph:
            out.append("<p>" + html.escape(" ".join(paragraph)) + "</p>")
            paragraph.clear()

    for line in text.splitlines():
        stripped = line.strip()
        bullet = re.match(r"^[-*] +(.*)$", stripped)
        heading = re.match(r"^(#{1,3}) +(.*)$", stripped)
        if bullet:
            flush()
            if not in_list:
                out.append("<ul>")
                in_list = True
            out.append("<li>" + html.escape(bullet.group(1)) + "</li>")
            continue
        if in_list:
            out.append("</ul>")
            in_list = False
        if heading:
            flush()
            level = len(heading.group(1)) + 1
            out.append("<h%d>%s</h%d>" % (level, html.escape(heading.group(2)), level))
        elif stripped:
            paragraph.append(stripped)
        else:
            flush()
    flush()
    if in_list:
        out.append("</ul>")
    return "\n".join(out) + "\n"


def validate(path, archive, url_prefix, require_channel):
    problems = []
    try:
        root = ET.parse(path).getroot()
    except (ET.ParseError, OSError) as error:
        return ["not well-formed XML: %s" % error]
    if root.tag != "rss" or root.get("version") != "2.0":
        problems.append("the root element must be <rss version=\"2.0\">")
    channel = root.find("channel")
    if channel is None:
        return problems + ["missing <channel>"]
    items = channel.findall("item")
    if not items:
        problems.append("the appcast has no <item>")
    seen = set()
    channels_seen = set()
    for index, item in enumerate(items, 1):
        label = "item %d" % index
        version = item.findtext("{%s}version" % SPARKLE)
        if not version or not re.fullmatch(r"[0-9]+(\.[0-9]+){0,2}", version.strip()):
            problems.append("%s: sparkle:version is missing or not numeric" % label)
        elif version.strip() in seen and item.findtext("{%s}channel" % SPARKLE) is None:
            problems.append("%s: sparkle:version %s appears twice" % (label, version.strip()))
        else:
            seen.add(version.strip())
        short = item.findtext("{%s}shortVersionString" % SPARKLE)
        if not short:
            problems.append("%s: sparkle:shortVersionString is missing" % label)
        date = item.findtext("pubDate")
        if not date or email.utils.parsedate_tz(date) is None:
            problems.append("%s: pubDate is missing or not an RFC 822 date" % label)
        minimum = item.findtext("{%s}minimumSystemVersion" % SPARKLE)
        if minimum is not None and not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", minimum.strip()):
            problems.append("%s: minimumSystemVersion must be three-part, like 14.0.0" % label)
        name = item.findtext("{%s}channel" % SPARKLE)
        if name:
            channels_seen.add(name.strip())
        enclosure = item.find("enclosure")
        if enclosure is None:
            problems.append("%s: missing <enclosure>" % label)
            continue
        url = urlparse(enclosure.get("url", ""))
        if url.scheme != "https" or not url.hostname or url.username or url.password:
            problems.append("%s: the enclosure url must be https without credentials" % label)
        if url_prefix and not enclosure.get("url", "").startswith(url_prefix):
            problems.append("%s: the enclosure url does not start with %s" % (label, url_prefix))
        signature = enclosure.get("{%s}edSignature" % SPARKLE)
        try:
            ok = bool(signature) and len(base64.b64decode(signature, validate=True)) == 64
        except (binascii.Error, ValueError):
            ok = False
        if not ok:
            problems.append("%s: sparkle:edSignature is missing or not a 64-byte base64 signature" % label)
        length = enclosure.get("length", "")
        if not length.isdigit() or int(length) <= 0:
            problems.append("%s: the enclosure length must be a positive integer" % label)
        elif archive and url.path.endswith("/" + os.path.basename(archive)) and int(length) != os.path.getsize(archive):
            problems.append("%s: the enclosure length %s is not the size of %s" % (label, length, archive))
    if require_channel and require_channel not in channels_seen:
        problems.append("no item is on the %s channel" % require_channel)
    return problems


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    notes = sub.add_parser("notes")
    notes.add_argument("source")
    notes.add_argument("target")
    check = sub.add_parser("validate")
    check.add_argument("file")
    check.add_argument("--archive")
    check.add_argument("--url-prefix")
    check.add_argument("--require-channel")
    args = parser.parse_args()
    if args.command == "notes":
        with open(args.source, encoding="utf-8") as handle:
            text = handle.read()
        fragment = text if args.source.endswith((".html", ".htm")) else markdown_to_html(text)
        with open(args.target, "w", encoding="utf-8") as handle:
            handle.write(fragment)
        return 0
    problems = validate(args.file, args.archive, args.url_prefix, args.require_channel)
    for problem in problems:
        print("appcast: " + problem, file=sys.stderr)
    if not problems:
        print("appcast: ok")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
