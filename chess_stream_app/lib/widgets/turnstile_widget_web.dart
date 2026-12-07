import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:ui_web' as ui_web;
import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;

/// Web-only Cloudflare Turnstile widget backed by `challenges.cloudflare.com/turnstile/v0/api.js`.
class TurnstileWidget extends StatefulWidget {
  final String siteKey;
  final ValueChanged<String> onVerified;
  final ValueChanged<String>? onError;

  const TurnstileWidget({
    super.key,
    required this.siteKey,
    required this.onVerified,
    this.onError,
  });

  @override
  State<TurnstileWidget> createState() => _TurnstileWidgetState();
}

class _TurnstileWidgetState extends State<TurnstileWidget> {
  static int _viewCounter = 0;
  late final String _viewType;
  late final web.HTMLDivElement _container;
  Timer? _pollTimer;
  int _attempts = 0;
  bool _rendered = false;
  JSAny? _widgetId;

  @override
  void initState() {
    super.initState();
    _viewCounter++;
    _viewType = 'cf-turnstile-box-$_viewCounter';
    _container = web.document.createElement('div') as web.HTMLDivElement;
    _container.style
      ..display = 'flex'
      ..justifyContent = 'center'
      ..alignItems = 'center'
      ..width = '100%'
      ..height = '100%';

    ui_web.platformViewRegistry.registerViewFactory(
      _viewType,
      (int viewId) => _container,
    );

    _pollTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      _tryRenderTurnstile();
    });
  }

  void _tryRenderTurnstile() {
    if (_rendered || !mounted) {
      _pollTimer?.cancel();
      return;
    }
    _attempts++;
    final turnstileObj = web.window.getProperty('turnstile'.toJS);
    if (turnstileObj != null && !turnstileObj.isUndefinedOrNull) {
      _rendered = true;
      _pollTimer?.cancel();
      try {
        final ts = turnstileObj as JSObject;
        final opts = JSObject();
        opts.setProperty('sitekey'.toJS, widget.siteKey.toJS);
        opts.setProperty('theme'.toJS, 'dark'.toJS);
        opts.setProperty('action'.toJS, 'guest_session'.toJS);
        opts.setProperty(
          'callback'.toJS,
          ((JSString token) {
            if (mounted) widget.onVerified(token.toDart);
          }).toJS,
        );
        opts.setProperty(
          'expired-callback'.toJS,
          (() {
            if (mounted && _widgetId != null) {
              try {
                ts.callMethod('reset'.toJS, _widgetId);
              } catch (_) {}
            }
          }).toJS,
        );
        opts.setProperty(
          'timeout-callback'.toJS,
          (() {
            if (mounted) {
              widget.onError?.call('Turnstile verification timed out.');
            }
          }).toJS,
        );
        opts.setProperty(
          'error-callback'.toJS,
          (() {
            if (mounted) {
              widget.onError?.call('Turnstile widget reported an error.');
            }
          }).toJS,
        );
        _widgetId = ts.callMethod('render'.toJS, _container, opts);
      } catch (e) {
        widget.onError?.call('Failed to initialize Turnstile: $e');
      }
      return;
    }

    if (_attempts >= 24) {
      _pollTimer?.cancel();
      widget.onError?.call('Turnstile script blocked or unreachable.');
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    if (_widgetId != null) {
      try {
        final turnstileObj = web.window.getProperty('turnstile'.toJS);
        if (turnstileObj != null && !turnstileObj.isUndefinedOrNull) {
          (turnstileObj as JSObject).callMethod('remove'.toJS, _widgetId);
        }
      } catch (_) {}
      _widgetId = null;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 76,
      width: double.infinity,
      child: HtmlElementView(viewType: _viewType),
    );
  }
}
