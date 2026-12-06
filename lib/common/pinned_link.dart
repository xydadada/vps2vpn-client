// Self-signed panels: HTTPS link, pin in fragment (server docs/phase2-api.md).
const _pinKey = 'vps2vpn-pin';
final _sha256Hex = RegExp(r'^[0-9a-f]{64}$');

String? _normPin(String? value) {
  final clean = value?.trim().toLowerCase();
  return clean != null && _sha256Hex.hasMatch(clean) ? clean : null;
}

Uri? _webUri(String link) {
  final uri = Uri.tryParse(link.trim());
  if (uri == null ||
      !(uri.isScheme('http') || uri.isScheme('https')) ||
      uri.host.isEmpty) {
    return null;
  }
  return uri;
}

String? pinnedLink(String httpsUrl, String pin) {
  final uri = _webUri(httpsUrl);
  final clean = _normPin(pin);
  if (uri == null || !uri.isScheme('https') || clean == null) return null;
  return uri.replace(fragment: '$_pinKey=$clean').toString();
}

String? linkPin(String link) {
  final uri = _webUri(link);
  if (uri == null || !uri.isScheme('https') || !uri.hasFragment) return null;
  final fragment = uri.fragment;
  if (!fragment.startsWith('$_pinKey=')) return null;
  return _normPin(fragment.substring(_pinKey.length + 1));
}

String installConfigLink(String url, Map<String, String> query) {
  final plain = _webUri(url);
  final secure = _webUri(query['https_url'] ?? '');
  if (plain == null ||
      secure == null ||
      !secure.isScheme('https') ||
      plain.host.toLowerCase() != secure.host.toLowerCase() ||
      plain.port != secure.port) {
    return url;
  }
  return pinnedLink(secure.removeFragment().toString(), query['pin'] ?? '') ??
      url;
}

/// [link] from [from]'s panel, sent pinned: stays on HTTPS with that pin.
String carryLinkPin(String from, String link) {
  final pin = linkPin(from);
  final uri = _webUri(link);
  if (pin == null || uri == null || linkPin(link) != null) return link;
  if (uri.isScheme('http') && !uri.hasPort) return link;
  return pinnedLink(
        uri
            .replace(scheme: 'https', port: uri.port)
            .removeFragment()
            .toString(),
        pin,
      ) ??
      link;
}

/// [link] for another app or phone: the plain-HTTP twin the panel serves.
String shareableLink(String link) {
  if (linkPin(link) == null) return link;
  final uri = Uri.parse(link.trim());
  return uri
      .replace(scheme: 'http', port: uri.port)
      .removeFragment()
      .toString();
}
