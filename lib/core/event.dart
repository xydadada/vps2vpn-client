import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:flutter/foundation.dart';

Map<String, Object?> _asStringMap(Map item) {
  return item is Map<String, Object?> ? item : Map<String, Object?>.from(item);
}

List<CoreEvent> coreEventsFromData(Object? data) {
  final events = <CoreEvent>[];
  if (data is Map) {
    try {
      events.add(CoreEvent.fromJson(_asStringMap(data)));
    } catch (error) {
      commonPrint.log(
        'Unable to parse Core event: ${error.runtimeType}',
        logLevel: LogLevel.error,
      );
    }
    return events;
  }
  if (data is! List) {
    return events;
  }
  for (final item in data) {
    if (item is! Map) {
      continue;
    }
    try {
      events.add(CoreEvent.fromJson(_asStringMap(item)));
    } catch (error) {
      commonPrint.log(
        'Unable to parse Core event: ${error.runtimeType}',
        logLevel: LogLevel.error,
      );
    }
  }
  return events;
}

abstract mixin class CoreEventListener {
  void onLog(Log log) {}

  void onDelay(Delay delay) {}

  void onRequest(TrackerInfo connection) {}

  void onRequestTraffic(Map<String, RequestTraffic> traffic) {}

  void onDns(DnsQuery dnsQuery) {}

  void onLoaded(String providerName) {}

  void onCrash(String message) {}

  void onGeoUpdate(
    String geoType,
    bool updating,
    bool skipped,
    String? error,
  ) {}

  void onRouteChanged(RouteSnapshot snapshot) {}

  void onDialerLoop(String proxyName) {}
}

class CoreEventManager {
  final _controller = StreamController<CoreEvent>();
  List<CoreEventListener>? _listenerSnapshot;

  CoreEventManager._() {
    _controller.stream.listen(_dispatch);
  }

  List<CoreEventListener> _currentListeners() {
    return _listenerSnapshot ??= List<CoreEventListener>.unmodifiable(
      _listeners,
    );
  }

  void _logDispatchError(CoreEventType type, Object error) {
    commonPrint.log(
      'Unable to dispatch Core event ${type.name}: ${error.runtimeType}',
      logLevel: LogLevel.error,
    );
  }

  void _dispatch(CoreEvent event) {
    if (_listeners.isEmpty) {
      return;
    }
    final listeners = _currentListeners();
    switch (event.type) {
      case CoreEventType.log:
        final Log payload;
        try {
          payload = Log.fromJson(event.data);
        } catch (error) {
          _logDispatchError(event.type, error);
          return;
        }
        for (final listener in listeners) {
          try {
            listener.onLog(payload);
          } catch (error) {
            _logDispatchError(event.type, error);
          }
        }
      case CoreEventType.delay:
        final Delay payload;
        try {
          payload = Delay.fromJson(event.data);
        } catch (error) {
          _logDispatchError(event.type, error);
          return;
        }
        for (final listener in listeners) {
          try {
            listener.onDelay(payload);
          } catch (error) {
            _logDispatchError(event.type, error);
          }
        }
      case CoreEventType.request:
        final TrackerInfo payload;
        try {
          payload = TrackerInfo.fromJson(event.data);
        } catch (error) {
          _logDispatchError(event.type, error);
          return;
        }
        for (final listener in listeners) {
          try {
            listener.onRequest(payload);
          } catch (error) {
            _logDispatchError(event.type, error);
          }
        }
      case CoreEventType.requestTraffic:
        final Map<String, RequestTraffic> payload;
        try {
          payload = {
            for (final Map item in event.data)
              item['id'] as String: (
                upload: (item['upload'] as num).toInt(),
                download: (item['download'] as num).toInt(),
              ),
          };
        } catch (error) {
          _logDispatchError(event.type, error);
          return;
        }
        for (final listener in listeners) {
          try {
            listener.onRequestTraffic(payload);
          } catch (error) {
            _logDispatchError(event.type, error);
          }
        }
      case CoreEventType.dns:
        final DnsQuery payload;
        try {
          payload = DnsQuery.fromJson(event.data);
        } catch (error) {
          _logDispatchError(event.type, error);
          return;
        }
        for (final listener in listeners) {
          try {
            listener.onDns(payload);
          } catch (error) {
            _logDispatchError(event.type, error);
          }
        }
      case CoreEventType.loaded:
        final String payload;
        try {
          payload = event.data as String;
        } catch (error) {
          _logDispatchError(event.type, error);
          return;
        }
        for (final listener in listeners) {
          try {
            listener.onLoaded(payload);
          } catch (error) {
            _logDispatchError(event.type, error);
          }
        }
      case CoreEventType.crash:
        final String payload;
        try {
          payload = event.data as String;
        } catch (error) {
          _logDispatchError(event.type, error);
          return;
        }
        for (final listener in listeners) {
          try {
            listener.onCrash(payload);
          } catch (error) {
            _logDispatchError(event.type, error);
          }
        }
      case CoreEventType.geoUpdate:
        final String geoType;
        final bool updating;
        final bool skipped;
        final String? geoError;
        try {
          final data = event.data as Map<String, dynamic>;
          geoType = data['type'] as String;
          updating = data['updating'] as bool;
          skipped = data['skipped'] as bool? ?? false;
          geoError = data['error'] as String?;
        } catch (error) {
          _logDispatchError(event.type, error);
          return;
        }
        for (final listener in listeners) {
          try {
            listener.onGeoUpdate(geoType, updating, skipped, geoError);
          } catch (error) {
            _logDispatchError(event.type, error);
          }
        }
      case CoreEventType.routeChanged:
        final RouteSnapshot payload;
        try {
          payload = RouteSnapshot.fromJson(_asStringMap(event.data as Map));
        } catch (error) {
          _logDispatchError(event.type, error);
          return;
        }
        for (final listener in listeners) {
          try {
            listener.onRouteChanged(payload);
          } catch (error) {
            _logDispatchError(event.type, error);
          }
        }
      case CoreEventType.dialerLoop:
        final String payload;
        try {
          payload = event.data as String;
        } catch (error) {
          _logDispatchError(event.type, error);
          return;
        }
        for (final listener in listeners) {
          try {
            listener.onDialerLoop(payload);
          } catch (error) {
            _logDispatchError(event.type, error);
          }
        }
    }
  }

  static final CoreEventManager instance = CoreEventManager._();

  final ObserverList<CoreEventListener> _listeners =
      ObserverList<CoreEventListener>();

  bool get hasListeners {
    return _listeners.isNotEmpty;
  }

  void sendEvent(CoreEvent event) {
    _controller.add(event);
  }

  void addListener(CoreEventListener listener) {
    _listeners.add(listener);
    _listenerSnapshot = null;
  }

  void removeListener(CoreEventListener listener) {
    _listeners.remove(listener);
    _listenerSnapshot = null;
  }
}

final coreEventManager = CoreEventManager.instance;
