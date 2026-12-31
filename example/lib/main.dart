import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:no_screenshot/no_screenshot.dart';
import 'package:no_screenshot/obscured_region.dart';
import 'package:no_screenshot/obscured_text.dart';
import 'package:no_screenshot/overlay_mode.dart';
import 'package:no_screenshot/screenshot_snapshot.dart';
import 'package:no_screenshot/secure_navigator_observer.dart';
import 'package:no_screenshot/secure_region.dart';
import 'package:no_screenshot/secure_widget.dart';

import 'app_localizations.dart';

// Screenshot prevention (off/on/toggle): works on Android, iOS, macOS,
// Windows, and Web (best-effort). No-op on Linux.
bool get _supportsProtection => kIsWeb || !Platform.isLinux;

// Visual overlays (image, blur, color) in app switcher: only Android, iOS,
// macOS show actual overlays. Windows/Linux/Web just track state or toggle
// protection without a visual overlay.
bool get _supportsOverlays =>
    !kIsWeb && (Platform.isAndroid || Platform.isIOS || Platform.isMacOS);

// Recording monitoring: works on Android, iOS, macOS, Windows, Linux.
// No-op on Web.
bool get _supportsRecordingMonitoring => !kIsWeb;

void main() {
  runApp(const MyApp());
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  bool _isRTL = false;

  void _toggleRTL(bool value) {
    setState(() => _isRTL = value);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'No Screenshot Example',
      theme: ThemeData(
        colorSchemeSeed: Colors.deepPurple,
        useMaterial3: true,
      ),
      locale: _isRTL ? const Locale('ar') : const Locale('en'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: HomePage(isRTL: _isRTL, onRTLChanged: _toggleRTL),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.isRTL, required this.onRTLChanged});

  final bool isRTL;
  final ValueChanged<bool> onRTLChanged;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _noScreenshot = NoScreenshot.instance;
  StreamSubscription<ScreenshotSnapshot>? _streamSubscription;
  bool _isMonitoring = false;
  bool _isRecordingMonitoring = false;
  bool _isOverlayImageOn = false;
  bool _isOverlayBlurOn = false;
  bool _isOverlayColorOn = false;
  int _selectedColor = 0xFF000000;
  double _blurRadius = 30.0;
  bool _callbacksActive = false;
  String _lastCallbackEvent = '';
  ScreenshotSnapshot _latestSnapshot = ScreenshotSnapshot(
    isScreenshotProtectionOn: false,
    wasScreenshotTaken: false,
    screenshotPath: '',
  );

  @override
  void initState() {
    super.initState();
    _streamSubscription = _noScreenshot.screenshotStream.listen((value) {
      if (!mounted) return;
      setState(() => _latestSnapshot = value);
      if (value.wasScreenshotTaken) {
        debugPrint('Screenshot taken at path: ${value.screenshotPath}');
        _showScreenshotAlert(value);
      }
    });

    // Set up granular callbacks (P15)
    _noScreenshot.onScreenshotDetected = (snapshot) {
      debugPrint('Callback: screenshot detected');
      if (!mounted) return;
      setState(() => _lastCallbackEvent = 'Screenshot detected');
    };
    _noScreenshot.onScreenRecordingStarted = (snapshot) {
      debugPrint('Callback: recording started');
      if (!mounted) return;
      setState(() => _lastCallbackEvent = 'Recording started');
    };
    _noScreenshot.onScreenRecordingStopped = (snapshot) {
      debugPrint('Callback: recording stopped');
      if (!mounted) return;
      setState(() => _lastCallbackEvent = 'Recording stopped');
    };
    _noScreenshot.startCallbacks();
    _callbacksActive = true;
  }

  @override
  void dispose() {
    _streamSubscription?.cancel();
    _noScreenshot.removeAllCallbacks();
    super.dispose();
  }

  // ── Screenshot Protection ──────────────────────────────────────────

  Future<void> _disableScreenshot() async {
    final result = await _noScreenshot.screenshotOff();
    debugPrint('screenshotOff: $result');
  }

  Future<void> _enableScreenshot() async {
    final result = await _noScreenshot.screenshotOn();
    debugPrint('screenshotOn: $result');
  }

  Future<void> _toggleScreenshot() async {
    final result = await _noScreenshot.toggleScreenshot();
    debugPrint('toggleScreenshot: $result');
  }

  // ── Screenshot Monitoring ──────────────────────────────────────────

  Future<void> _startMonitoring() async {
    await _noScreenshot.startScreenshotListening();
    setState(() => _isMonitoring = true);
  }

  Future<void> _stopMonitoring() async {
    await _noScreenshot.stopScreenshotListening();
    setState(() => _isMonitoring = false);
  }

  // ── Recording Monitoring ───────────────────────────────────────────

  Future<void> _startRecordingMonitoring() async {
    await _noScreenshot.startScreenRecordingListening();
    setState(() => _isRecordingMonitoring = true);
  }

  Future<void> _stopRecordingMonitoring() async {
    await _noScreenshot.stopScreenRecordingListening();
    setState(() => _isRecordingMonitoring = false);
  }

  // ── Set Overlay Image ──────────────────────────────────────────────

  Future<void> _toggleScreenshotWithImage() async {
    final result = await _noScreenshot.toggleScreenshotWithImage();
    debugPrint('toggleScreenshotWithImage: $result');
    setState(() {
      _isOverlayImageOn = result;
      if (result) {
        _isOverlayBlurOn = false;
        _isOverlayColorOn = false;
      }
    });
  }

  Future<void> _toggleScreenshotWithBlur() async {
    final result =
        await _noScreenshot.toggleScreenshotWithBlur(blurRadius: _blurRadius);
    debugPrint('toggleScreenshotWithBlur: $result (radius: $_blurRadius)');
    setState(() {
      _isOverlayBlurOn = result;
      if (result) {
        _isOverlayImageOn = false;
        _isOverlayColorOn = false;
      }
    });
  }

  Future<void> _toggleScreenshotWithColor() async {
    final result =
        await _noScreenshot.toggleScreenshotWithColor(color: _selectedColor);
    debugPrint(
        'toggleScreenshotWithColor: $result (color: 0x${_selectedColor.toRadixString(16).toUpperCase()})');
    setState(() {
      _isOverlayColorOn = result;
      if (result) {
        _isOverlayImageOn = false;
        _isOverlayBlurOn = false;
      }
    });
  }

  // ── UI ─────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(l.appTitle),
        actions: [
          Text(l.rtl),
          Switch(
            value: widget.isRTL,
            onChanged: widget.onRTLChanged,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_supportsProtection) ...[
            _buildSection(
              title: l.protectionSectionTitle,
              subtitle: l.platformSubtitle,
              children: [
                _StatusRow(
                  label: l.protection,
                  isOn: _latestSnapshot.isScreenshotProtectionOn,
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _FeatureButton(
                        label: l.disableScreenshot,
                        subtitle: l.blocksCapture,
                        onPressed: _disableScreenshot,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _FeatureButton(
                        label: l.enableScreenshot,
                        subtitle: l.allowsCapture,
                        onPressed: _enableScreenshot,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                _FeatureButton(
                  label: l.toggleScreenshot,
                  subtitle: l.toggleScreenshotSubtitle,
                  onPressed: _toggleScreenshot,
                ),
              ],
            ),
            const SizedBox(height: 16),
          ],
          _buildSection(
            title: l.monitoringSectionTitle,
            subtitle: l.platformSubtitle,
            children: [
              _StatusRow(
                label: l.monitoring,
                isOn: _isMonitoring,
              ),
              const SizedBox(height: 8),
              _SnapshotInfo(snapshot: _latestSnapshot),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _FeatureButton(
                      label: l.enableMonitoring,
                      subtitle: l.startListening,
                      onPressed: _startMonitoring,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _FeatureButton(
                      label: l.disableMonitoring,
                      subtitle: l.stopListening,
                      onPressed: _stopMonitoring,
                    ),
                  ),
                ],
              ),
            ],
          ),
          if (_supportsRecordingMonitoring) ...[
            const SizedBox(height: 16),
            _buildSection(
              title: l.recordingMonitoringSectionTitle,
              subtitle: l.platformSubtitle,
              children: [
                _StatusRow(
                  label: l.recordingMonitoring,
                  isOn: _isRecordingMonitoring,
                ),
                const SizedBox(height: 8),
                _StatusRow(
                  label: l.screenRecording,
                  isOn: _latestSnapshot.isScreenRecording,
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _FeatureButton(
                        label: l.enableRecordingMonitoring,
                        subtitle: l.startRecordingListening,
                        onPressed: _startRecordingMonitoring,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _FeatureButton(
                        label: l.disableRecordingMonitoring,
                        subtitle: l.stopRecordingListening,
                        onPressed: _stopRecordingMonitoring,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ],
          const SizedBox(height: 16),
          _buildSection(
            title: l.callbacksSectionTitle,
            subtitle: l.callbacksSubtitle,
            children: [
              _StatusRow(
                label: l.callbacks,
                isOn: _callbacksActive,
              ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '${l.lastCallbackEvent}: ${_lastCallbackEvent.isEmpty ? l.noEventsYet : _lastCallbackEvent}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
          if (_supportsOverlays) ...[
            const SizedBox(height: 16),
            _buildSection(
              title: l.overlaySectionTitle,
              subtitle: l.platformSubtitle,
              children: [
                _StatusRow(
                  label: l.overlay,
                  isOn: _isOverlayImageOn,
                ),
                const SizedBox(height: 12),
                _FeatureButton(
                  label: l.toggleScreenshotWithImage,
                  subtitle: l.overlaySubtitle,
                  onPressed: _toggleScreenshotWithImage,
                ),
              ],
            ),
            const SizedBox(height: 16),
            _buildSection(
              title: l.blurOverlaySectionTitle,
              subtitle: l.platformSubtitle,
              children: [
                _StatusRow(
                  label: l.blurOverlay,
                  isOn: _isOverlayBlurOn,
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    const Text('Radius'),
                    Expanded(
                      child: Slider(
                        value: _blurRadius,
                        min: 1,
                        max: 100,
                        divisions: 99,
                        label: _blurRadius.round().toString(),
                        onChanged: (value) {
                          setState(() => _blurRadius = value);
                          _noScreenshot.screenshotWithBlur(blurRadius: value);
                          if (!_isOverlayBlurOn) {
                            setState(() {
                              _isOverlayBlurOn = true;
                              _isOverlayImageOn = false;
                              _isOverlayColorOn = false;
                            });
                          }
                        },
                      ),
                    ),
                    SizedBox(
                      width: 36,
                      child: Text(
                        _blurRadius.round().toString(),
                        textAlign: TextAlign.end,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                _FeatureButton(
                  label: l.toggleScreenshotWithBlur,
                  subtitle: l.blurOverlaySubtitle,
                  onPressed: _toggleScreenshotWithBlur,
                ),
              ],
            ),
            const SizedBox(height: 16),
            _buildSection(
              title: l.colorOverlaySectionTitle,
              subtitle: l.platformSubtitle,
              children: [
                _StatusRow(
                  label: l.colorOverlay,
                  isOn: _isOverlayColorOn,
                ),
                const SizedBox(height: 12),
                _ColorPicker(
                  selectedColor: _selectedColor,
                  onColorSelected: (color) {
                    setState(() => _selectedColor = color);
                    if (_isOverlayColorOn) {
                      _noScreenshot.screenshotWithColor(color: color);
                    }
                  },
                ),
                const SizedBox(height: 12),
                _FeatureButton(
                  label: l.toggleScreenshotWithColor,
                  subtitle: l.colorOverlaySubtitle,
                  onPressed: _toggleScreenshotWithColor,
                ),
              ],
            ),
          ],
          if (_supportsProtection) ...[
            const SizedBox(height: 16),
            _buildSection(
              title: l.secureWidgetSectionTitle,
              subtitle: l.secureWidgetSubtitle,
              children: [
                _FeatureButton(
                  label: l.openSecureWidgetDemo,
                  subtitle: l.secureWidgetDemoSubtitle,
                  onPressed: () {
                    Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => const _SecureWidgetDemoPage(),
                    ));
                  },
                ),
              ],
            ),
            const SizedBox(height: 16),
            _buildSection(
              title: l.perRouteSectionTitle,
              subtitle: l.perRouteSubtitle,
              children: [
                _FeatureButton(
                  label: l.openPerRouteDemo,
                  subtitle: l.perRouteDemoSubtitle,
                  onPressed: () {
                    Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => const _PerRouteDemoHub(),
                    ));
                  },
                ),
              ],
            ),
          ],
          const SizedBox(height: 16),
          _buildSection(
            title: l.perWidgetSectionTitle,
            subtitle: l.perWidgetSubtitle,
            children: [
              _FeatureButton(
                label: l.openPerWidgetDemo,
                subtitle: l.perWidgetDemoSubtitle,
                onPressed: () {
                  Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const _PerWidgetDemoPage(),
                  ));
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSection({
    required String title,
    required String subtitle,
    required List<Widget> children,
  }) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              runAlignment: WrapAlignment.center,
              children: [
                Text(
                  title,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(width: 8),
                Chip(
                  label: Text(subtitle),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
            const SizedBox(height: 12),
            ...children,
          ],
        ),
      ),
    );
  }

  void _showScreenshotAlert(ScreenshotSnapshot snapshot) {
    final l = AppLocalizations.of(context);
    final details = StringBuffer('${l.path}: ${snapshot.screenshotPath}');
    if (snapshot.timestamp > 0) {
      details.write(
          '\nTime: ${DateTime.fromMillisecondsSinceEpoch(snapshot.timestamp)}');
    }
    if (snapshot.sourceApp.isNotEmpty) {
      details.write('\nSource: ${snapshot.sourceApp}');
    }
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.warning_amber_outlined,
            size: 48, color: Colors.red),
        title: Text(l.screenshotDetected),
        content: Text(details.toString()),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l.ok),
          ),
        ],
      ),
    );
  }
}

// ── Reusable Widgets ───────────────────────────────────────────────────

class _FeatureButton extends StatelessWidget {
  const _FeatureButton({
    required this.label,
    required this.subtitle,
    required this.onPressed,
  });

  final String label;
  final String subtitle;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
          alignment: AlignmentDirectional.centerStart,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(6),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label),
            Text(
              subtitle,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

class _ColorPicker extends StatelessWidget {
  const _ColorPicker({
    required this.selectedColor,
    required this.onColorSelected,
  });

  final int selectedColor;
  final ValueChanged<int> onColorSelected;

  static const _presetColors = <int>[
    0xFF000000, // Black
    0xFFFFFFFF, // White
    0xFFE53935, // Red
    0xFF1E88E5, // Blue
    0xFF43A047, // Green
    0xFF8E24AA, // Purple
    0xFFFB8C00, // Orange
    0xFF00897B, // Teal
  ];

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: _presetColors.map((color) {
        final isSelected = color == selectedColor;
        return GestureDetector(
          onTap: () => onColorSelected(color),
          child: Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: Color(color),
              shape: BoxShape.circle,
              border: Border.all(
                color: isSelected
                    ? Theme.of(context).colorScheme.primary
                    : Colors.grey.shade400,
                width: isSelected ? 3 : 1,
              ),
            ),
            child: isSelected
                ? Icon(
                    Icons.check,
                    size: 18,
                    color: color == 0xFFFFFFFF ? Colors.black : Colors.white,
                  )
                : null,
          ),
        );
      }).toList(),
    );
  }
}

class _StatusRow extends StatelessWidget {
  const _StatusRow({required this.label, required this.isOn});

  final String label;
  final bool isOn;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Row(
      children: [
        Text('$label: ', style: Theme.of(context).textTheme.bodyMedium),
        Container(
          width: 12,
          height: 12,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: isOn ? Colors.green : Colors.grey,
          ),
        ),
        const SizedBox(width: 6),
        Text(isOn ? l.on : l.off),
      ],
    );
  }
}

class _SnapshotInfo extends StatelessWidget {
  const _SnapshotInfo({required this.snapshot});

  final ScreenshotSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final style = Theme.of(context).textTheme.bodySmall;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${l.protectionActive}: ${snapshot.isScreenshotProtectionOn}',
              style: style?.copyWith(
                  color: snapshot.isScreenshotProtectionOn
                      ? Colors.green
                      : Colors.red)),
          Text('${l.screenshotTaken}: ${snapshot.wasScreenshotTaken}',
              style: style),
          Text('${l.screenRecording}: ${snapshot.isScreenRecording}',
              style: style?.copyWith(
                  color: snapshot.isScreenRecording ? Colors.red : null)),
          Text('${l.path}: ${snapshot.screenshotPath}', style: style),
          if (snapshot.timestamp > 0)
            Text(
                'Timestamp: ${DateTime.fromMillisecondsSinceEpoch(snapshot.timestamp)}',
                style: style),
          if (snapshot.sourceApp.isNotEmpty)
            Text('Source app: ${snapshot.sourceApp}', style: style),
        ],
      ),
    );
  }
}

// ── SecureWidget Demo ─────────────────────────────────────────────────

class _SecureWidgetDemoPage extends StatelessWidget {
  const _SecureWidgetDemoPage();

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return SecureWidget(
      mode: OverlayMode.blur,
      blurRadius: 30.0,
      child: Scaffold(
        appBar: AppBar(title: Text(l.secureWidgetDemoTitle)),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              l.secureWidgetDemoBody,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyLarge,
            ),
          ),
        ),
      ),
    );
  }
}

// ── Per-Widget Demo ───────────────────────────────────────────────────

/// A pay statement whose values stay hidden until revealed (ObscuredText,
/// ObscuredRegion) and, hidden or revealed, out of screenshots and recordings
/// (SecureRegion). The rest of the page stays visible and capturable.
class _PerWidgetDemoPage extends StatefulWidget {
  const _PerWidgetDemoPage();

  @override
  State<_PerWidgetDemoPage> createState() => _PerWidgetDemoPageState();
}

class _PerWidgetDemoPageState extends State<_PerWidgetDemoPage> {
  // One controller for all the values, so the eye button reveals them
  // together. They are hidden again 30 seconds later.
  final _reveal = ObscuredRegionController(
    autoObscureAfter: const Duration(seconds: 30),
  );
  int _netPay = 4250;

  @override
  void dispose() {
    _reveal.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final valueStyle = theme.textTheme.titleMedium;

    Widget row(String label, Widget value) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Expanded(child: Text(label)),
            const SizedBox(width: 16),
            value,
          ],
        ),
      );
    }

    // Hidden until revealed, with the part of the text that says what it is
    // left readable, and kept out of captures either way.
    Widget sensitive(
      String value,
      ObscuringMask mask, {
      String? obscuringCharacter,
    }) {
      return SecureRegion(
        child: ObscuredText(
          value,
          mask: mask,
          obscuringCharacter: obscuringCharacter,
          controller: _reveal,
          semanticsLabel: l.perWidgetHidden,
          style: valueStyle,
        ),
      );
    }

    final thousands = _netPay ~/ 1000;
    final rest = (_netPay % 1000).toString().padLeft(3, '0');

    return Scaffold(
      appBar: AppBar(title: Text(l.perWidgetDemoTitle)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(l.perWidgetDemoBody, style: theme.textTheme.bodyLarge),
          if (!SecureRegion.isSupported) ...[
            const SizedBox(height: 8),
            Text(l.perWidgetDemoUnsupported, style: theme.textTheme.bodySmall),
          ],
          const SizedBox(height: 16),
          Card(
            color: theme.colorScheme.surfaceContainerHigh,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: DefaultTextStyle.merge(
                style: valueStyle,
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(child: Text(l.perWidgetProfile)),
                        ListenableBuilder(
                          listenable: _reveal,
                          builder: (context, _) => IconButton(
                            tooltip: _reveal.isObscured
                                ? l.perWidgetShow
                                : l.perWidgetHide,
                            icon: Icon(_reveal.isObscured
                                ? Icons.visibility
                                : Icons.visibility_off),
                            onPressed: _reveal.toggle,
                          ),
                        ),
                      ],
                    ),
                    DefaultTextStyle.merge(
                      style: theme.textTheme.bodyMedium,
                      child: Column(
                        children: [
                          row(l.perWidgetName,
                              Text('Jane Appleseed', style: valueStyle)),
                          row(
                            l.perWidgetBalance,
                            sensitive(
                                '\$$thousands,$rest.00', ObscuringMask.money),
                          ),
                          row(
                            l.perWidgetSsn,
                            sensitive('078-05-1120', ObscuringMask.ssn),
                          ),
                          row(
                            l.perWidgetDob,
                            sensitive('04/23/1987', ObscuringMask.date),
                          ),
                          row(
                            l.perWidgetAccount,
                            sensitive(
                              '4242 4242 4242 4242',
                              ObscuringMask.cardNumber,
                              obscuringCharacter: '•',
                            ),
                          ),
                          // Any widget can be hidden, not only a text, and
                          // the two widgets nest either way around.
                          row(
                            l.perWidgetAddress,
                            ObscuredRegion(
                              controller: _reveal,
                              semanticsLabel: l.perWidgetHidden,
                              child: SecureRegion(
                                child: Text(
                                  '1 Infinite Loop\nCupertino, CA 95014',
                                  textAlign: TextAlign.end,
                                  style: valueStyle,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () => setState(() => _netPay += 125),
            child: Text(l.perWidgetChange),
          ),
        ],
      ),
    );
  }
}

// ── Per-Route Demo ────────────────────────────────────────────────────

final _secureNavigatorObserver = SecureNavigatorObserver(
  policies: {
    '/payment': const SecureRouteConfig(mode: OverlayMode.secure),
    '/profile':
        const SecureRouteConfig(mode: OverlayMode.blur, blurRadius: 50.0),
    '/public': const SecureRouteConfig(mode: OverlayMode.none),
  },
  defaultConfig: const SecureRouteConfig(mode: OverlayMode.none),
);

class _PerRouteDemoHub extends StatelessWidget {
  const _PerRouteDemoHub();

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Navigator(
      observers: [_secureNavigatorObserver],
      onGenerateRoute: (settings) {
        switch (settings.name) {
          case '/payment':
            return MaterialPageRoute(
              settings: settings,
              builder: (_) => _DemoRoutePage(
                title: l.paymentPage,
                body: l.paymentPageBody,
                color: Colors.red.shade50,
              ),
            );
          case '/profile':
            return MaterialPageRoute(
              settings: settings,
              builder: (_) => _DemoRoutePage(
                title: l.profilePage,
                body: l.profilePageBody,
                color: Colors.blue.shade50,
              ),
            );
          case '/public':
            return MaterialPageRoute(
              settings: settings,
              builder: (_) => _DemoRoutePage(
                title: l.publicPage,
                body: l.publicPageBody,
                color: Colors.green.shade50,
              ),
            );
          default:
            return MaterialPageRoute(
              settings: settings,
              builder: (_) => _PerRouteMainPage(),
            );
        }
      },
    );
  }
}

class _PerRouteMainPage extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(l.perRouteSectionTitle),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _FeatureButton(
            label: l.goToPayment,
            subtitle: 'OverlayMode.secure',
            onPressed: () => Navigator.of(context).pushNamed('/payment'),
          ),
          const SizedBox(height: 8),
          _FeatureButton(
            label: l.goToProfile,
            subtitle: 'OverlayMode.blur (radius: 50)',
            onPressed: () => Navigator.of(context).pushNamed('/profile'),
          ),
          const SizedBox(height: 8),
          _FeatureButton(
            label: l.goToPublic,
            subtitle: 'OverlayMode.none',
            onPressed: () => Navigator.of(context).pushNamed('/public'),
          ),
        ],
      ),
    );
  }
}

class _DemoRoutePage extends StatelessWidget {
  const _DemoRoutePage({
    required this.title,
    required this.body,
    required this.color,
  });

  final String title;
  final String body;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      backgroundColor: color,
      appBar: AppBar(title: Text(title)),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                body,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyLarge,
              ),
              const SizedBox(height: 24),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(l.back),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
