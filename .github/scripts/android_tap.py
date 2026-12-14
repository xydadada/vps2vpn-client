"""Find the centre of one enabled Android control in a fresh UI dump."""
import re
import sys
import xml.etree.ElementTree as ET


def target(xml, pattern, title=''):
    try:
        nodes = list(ET.fromstring(xml).iter('node'))
    except ET.ParseError:
        return None

    def matches(node, regex):
        return any(regex.search(node.get(key, '').strip()) for key in ('text', 'content-desc'))

    heading = re.compile(title, re.I)
    if title and not any(matches(node, heading) for node in nodes):
        return None
    label = re.compile(pattern, re.I)
    for node in nodes:
        if node.get('enabled') == 'false' or not matches(node, label):
            continue
        bounds = re.fullmatch(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', node.get('bounds', ''))
        if bounds:
            left, top, right, bottom = map(int, bounds.groups())
            if left < right and top < bottom:
                return (left + right) // 2, (top + bottom) // 2
    return None


if __name__ == '__main__':
    point = target(sys.stdin.buffer.read(), *sys.argv[1:])
    if point is None:
        sys.exit(1)
    print(*point)
