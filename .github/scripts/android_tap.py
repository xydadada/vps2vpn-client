"""Find the centre of one enabled Android control in a fresh UI dump."""
import re
import sys
import xml.etree.ElementTree as ET


def nodes_in(xml):
    try:
        return list(ET.fromstring(xml).iter('node'))
    except ET.ParseError:
        return []


def matching(nodes, pattern):
    regex = re.compile(pattern, re.I)
    return (node for node in nodes
            if any(regex.search(node.get(key, '').strip()) for key in ('text', 'content-desc')))


def centre(node):
    if node.get('enabled') == 'false':
        return None
    bounds = re.fullmatch(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', node.get('bounds', ''))
    if bounds:
        left, top, right, bottom = map(int, bounds.groups())
        if left < right and top < bottom:
            return (left + right) // 2, (top + bottom) // 2
    return None


def target(xml, pattern, title=''):
    nodes = nodes_in(xml)
    if title and next(matching(nodes, title), None) is None:
        return None
    return next((point for node in matching(nodes, pattern) if (point := centre(node))), None)


def first_run(xml, package):
    """Choose one action from a fresh CI emulator snapshot. A sent tap can be lost."""
    nodes = [n for n in nodes_in(xml) if n.get('package') == package]
    row = next(matching(nodes, r'^(I have read and understand this statement|我已阅读并理解此声明)$'), None)
    agree = next(matching(nodes, r'^(Agree|同意)$'), None)
    if row is None and agree is None:
        # Both the empty home and the import dialog can have an Import button.
        if (next(matching(nodes, r'^(Import|导入)$'), None) is not None and
                next(matching(nodes, r'^(Paste|Paste from clipboard|粘贴|从剪贴板粘贴)$'), None) is not None):
            return ('home',)
    elif row is not None and agree is not None:
        box = next((n for n in row.iter('node') if n.get('checkable') == 'true'), None)
        if box is not None and centre(row):
            if box.get('checked') == 'true' and (point := centre(agree)):
                return ('agree', *point)
            if box.get('checked') == 'false' and agree.get('enabled') == 'false' and (point := centre(box)):
                return ('tick', *point)
    return ('wait',)


if __name__ == '__main__':
    if sys.argv[1] == '--first-run':
        print(*first_run(sys.stdin.buffer.read(), sys.argv[2]))
        sys.exit(0)
    point = target(sys.stdin.buffer.read(), *sys.argv[1:])
    if point is None:
        sys.exit(1)
    print(*point)
