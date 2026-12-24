import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../data/aus_portal.dart';

/// In-app Cloudflare verification for an Aditya University sign-in.
///
/// The portal protects its login form with Turnstile in "always" appearance.
/// A fresh phone WebView has no clearance cookie yet, and a headless WebView
/// cannot tap the check when Cloudflare asks for interaction. This screen shows
/// the real portal inside Handy once, fills the student's ID and portal
/// password itself, waits for the Turnstile token, and submits. It closes when
/// the portal lands on StudentMaster.aspx with a session cookie; the same
/// WebView cookie store then lets [AusPortal] sync headlessly afterwards.
class AusLoginScreen extends StatefulWidget {
  const AusLoginScreen({
    super.key,
    required this.rollNumber,
    required this.password,
  });

  final String rollNumber;
  final String password;

  @override
  State<AusLoginScreen> createState() => _AusLoginScreenState();
}

class _AusLoginScreenState extends State<AusLoginScreen> {
  static const _host = 'info.aec.edu.in';
  static const _loginPath = '/aus/default.aspx';
  static const _studentMasterPath = '/aus/studentmaster.aspx';

  bool _loading = true;
  bool _working = false;
  bool _attempted = false;
  bool _finished = false;
  String? _notice;

  @override
  void dispose() {
    _finished = true;
    super.dispose();
  }

  Future<void> _onLoadStart(
    InAppWebViewController controller,
    WebUri? url,
  ) async {
    if (!mounted || _finished) return;
    setState(() => _loading = true);
  }

  Future<void> _onLoadStop(
    InAppWebViewController controller,
    WebUri? url,
  ) async {
    if (!mounted || _finished) return;
    if (url == null || url.scheme != 'https' || url.host != _host) return;
    setState(() => _loading = false);
    final path = url.path.toLowerCase();
    if (path == _studentMasterPath) {
      await _completeLogin(controller, url.toString());
      return;
    }
    if (path != _loginPath) return;
    if (_working) return;
    if (_attempted) {
      await _showPortalError(controller);
      return;
    }
    _working = true;
    try {
      await _fillAndSubmit(controller);
    } catch (_) {
      if (mounted && !_finished) {
        setState(
          () => _notice =
              'The portal page did not respond. Go back and try again.',
        );
      }
    } finally {
      _working = false;
    }
  }

  /// Polls for the form, waits for Turnstile's token (the student can tap the
  /// check on the visible page), then lets the portal's own JS encrypt the
  /// password and submits the login form.
  Future<void> _fillAndSubmit(InAppWebViewController controller) async {
    var formReady = false;
    for (var i = 0; i < 30 && mounted && !_finished; i++) {
      final ready = await controller.evaluateJavascript(
        source: "document.querySelector('#txtUserId') !== null",
      );
      if (ready == true) {
        formReady = true;
        break;
      }
      await Future.delayed(const Duration(milliseconds: 300));
    }
    if (!formReady || !mounted || _finished) return;

    final hasTurnstile = await controller.evaluateJavascript(
      source: '''
      document.querySelector('.cf-turnstile') !== null ||
      document.querySelector('[name="cf-turnstile-response"]') !== null ||
      document.querySelector('iframe[src*="cloudflare"]') !== null
    ''',
    );
    if (hasTurnstile == true) {
      if (mounted && !_finished) {
        setState(
          () => _notice =
              'If Cloudflare asks, tap the verification box. Handy will continue by itself.',
        );
      }
      var verified = false;
      // The student may need a few seconds to tap the check. Keep watching for
      // up to five minutes while this screen is open.
      for (var i = 0; i < 600 && mounted && !_finished; i++) {
        String token = '';
        try {
          final value = await controller.evaluateJavascript(
            source:
                "var el = document.querySelector('[name=\"cf-turnstile-response\"]'); el ? el.value : '';",
          );
          token = value?.toString().trim() ?? '';
        } catch (_) {
          return;
        }
        if (token.isNotEmpty) {
          verified = true;
          break;
        }
        await Future.delayed(const Duration(milliseconds: 500));
      }
      if (!verified || !mounted || _finished) {
        if (mounted && !_finished) {
          setState(
            () => _notice =
                'Verification timed out. Go back and start sign-in again.',
          );
        }
        return;
      }
    }

    if (!mounted || _finished) return;
    final roll = jsonEncode(widget.rollNumber);
    final password = jsonEncode(widget.password);
    final js =
        '''
      (function() {
        var user = document.querySelector('#txtUserId');
        var pass = document.querySelector('#txtPassword');
        var radio = document.querySelector('#rbtStudent');
        if (user) user.value = $roll;
        if (pass) pass.value = $password;
        if (radio) {
          radio.checked = true;
          radio.dispatchEvent(new Event('change', { bubbles: true }));
        }
        // Same steps as the portal's own onkeyup/onblur handlers.
        if (typeof encryptJSText === 'function') encryptJSText(1);
        if (typeof setValue === 'function') setValue(1);
        var btn = document.querySelector('#btnLogin');
        if (btn) {
          btn.click();
        } else {
          var form = document.querySelector('form');
          if (form) form.submit();
        }
      })();
    ''';
    _attempted = true;
    await controller.evaluateJavascript(source: js);
  }

  /// After a failed attempt the portal reloads default.aspx and puts the reason
  /// in lblResult/lblError. Stop auto-submitting and let the student edit the
  /// fields on the page or go back.
  Future<void> _showPortalError(InAppWebViewController controller) async {
    String message = '';
    try {
      final raw = await controller.evaluateJavascript(
        source: '''
        (function() {
          var a = document.querySelector('#lblResult');
          var b = document.querySelector('#lblError');
          return ((a && a.textContent) || '') + ' ' + ((b && b.textContent) || '');
        })();
      ''',
      );
      message = raw?.toString().trim() ?? '';
    } catch (_) {}
    if (!mounted || _finished) return;
    setState(() {
      _notice = message.isNotEmpty
          ? 'The portal says: $message Check your ID and password, or go back and edit them.'
          : 'The portal reloaded the login page. Check your ID and password, or go back and edit them.';
    });
  }

  Future<void> _completeLogin(
    InAppWebViewController controller,
    String url,
  ) async {
    if (_finished) return;
    try {
      final cookies = await CookieManager.instance().getCookies(
        url: WebUri(url),
      );
      final names = {for (final cookie in cookies) cookie.name};
      if (!names.contains('ASP.NET_SessionId') || !names.contains('frmAuth')) {
        if (mounted && !_finished) {
          setState(
            () => _notice =
                'The portal did not finish signing in. Go back and try again.',
          );
        }
        return;
      }
      final ua = await controller.evaluateJavascript(
        source: 'navigator.userAgent',
      );
      if (ua is String && ua.isNotEmpty) {
        await AusPortal.rememberUserAgent(ua);
      }
      if (!mounted || _finished) return;
      _finished = true;
      Navigator.of(context).pop(true);
    } catch (_) {
      if (mounted && !_finished) {
        setState(
          () => _notice =
              'Could not read the college login. Go back and try again.',
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Verify with Aditya University')),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            color: theme.colorScheme.surfaceContainerHighest,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Text(
              'Handy fills your student ID and college portal password here once. '
              'Complete the Cloudflare check if it appears; your details stay private to this phone.',
              style: theme.textTheme.bodySmall,
            ),
          ),
          if (_notice != null)
            Container(
              width: double.infinity,
              color: theme.colorScheme.errorContainer,
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
              child: Text(
                _notice!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onErrorContainer,
                ),
              ),
            ),
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: InAppWebView(
              initialUrlRequest: URLRequest(
                url: WebUri('https://$_host$_loginPath'),
              ),
              initialSettings: InAppWebViewSettings(
                javaScriptEnabled: true,
                domStorageEnabled: true,
                databaseEnabled: true,
                thirdPartyCookiesEnabled: true,
                javaScriptCanOpenWindowsAutomatically: true,
              ),
              onLoadStart: _onLoadStart,
              onLoadStop: _onLoadStop,
            ),
          ),
        ],
      ),
    );
  }
}
