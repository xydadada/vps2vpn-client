"""Prints what one Test Lab phone saw, with the subscription, its host and
every address blanked. Usage: summary.py <device results dir>; the link comes
from the SUB environment variable."""

import html
import ipaddress
import os
import pathlib
import re
import sys
import urllib.parse

root = pathlib.Path(sys.argv[1])
sub = os.environ.get('SUB', '')
secrets = [s for s in (sub, sub.encode().hex(), urllib.parse.quote(sub, safe=''),
                       urllib.parse.urlsplit(sub).hostname if sub else '') if s]
ipv6 = re.compile(r'(?<![0-9A-Za-z_])[0-9A-Fa-f:.]+(?:%[0-9A-Za-z_.~-]+)?(?![0-9A-Za-z_:])')


def mask_ipv6(match):
    candidate = match.group(0)
    literal = candidate.rstrip('.')
    if literal.count(':') < 2:
        return candidate
    try:
        ipaddress.IPv6Address(literal.split('%', 1)[0])
    except ipaddress.AddressValueError:
        return candidate
    return 'REDACTED' + candidate[len(literal):]


def scrub(text):
    # Test reports are XML, so the link may arrive as &amp; or &#38;.
    text = html.unescape(text)
    for secret in secrets:
        text = text.replace(secret, '<hidden>').replace(html.unescape(secret), '<hidden>')
    text = ipv6.sub(mask_ipv6, text)
    return re.sub(r'\b\d{1,3}(\.\d{1,3}){3}\b', 'REDACTED', text)


def lines(pattern, keep, last=False):
    found = []
    for path in sorted(root.rglob(pattern)):
        found += [l for l in path.read_text(errors='replace').splitlines() if keep.search(l)]
    return found[-120:] if last else found[:120]


steps = re.compile(r'PASS |NOTE |INSTRUMENTATION_STATUS: stack=|AssertionError|Exception')
crash = re.compile(r'FATAL EXCEPTION|AndroidRuntime|ANR in|vps2vpn-testlab|com\.vps2vpn\.client')
print('-- steps')
print(scrub('\n'.join(lines('instrumentation.results', steps))))
print('-- failures')
for path in sorted(root.rglob('test_result_*.xml')):
    for failure in re.findall(r'<failure[^>]*>(.{0,2000}?)</failure>', path.read_text(errors='replace'), re.S):
        print(scrub(failure))
print('-- logcat')
print(scrub('\n'.join(lines('logcat', crash, last=True))))
