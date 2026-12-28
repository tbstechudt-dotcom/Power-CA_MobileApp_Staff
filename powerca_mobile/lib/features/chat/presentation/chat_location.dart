import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:geocoding/geocoding.dart' as geo;
import 'package:geolocator/geolocator.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/theme.dart';
import '../../../shared/widgets/soft_page.dart';

/// A place picked to share in chat.
typedef ChatLocationPick = ({
  double latitude,
  double longitude,
  String? address,
});

/// Bottom sheet that finds the phone's current location (asking for
/// permission if needed), shows it, and returns it when "Send" is tapped.
Future<ChatLocationPick?> showChatLocationSheet(BuildContext context) {
  return showModalBottomSheet<ChatLocationPick>(
    context: context,
    isScrollControlled: true,
    builder: (_) => const _LocationSheet(),
  );
}

/// Opens a shared location in the phone's maps app (Google Maps etc.).
Future<bool> openChatLocation(double latitude, double longitude) {
  final uri = Uri.parse(
    'https://www.google.com/maps/search/?api=1&query=$latitude,$longitude',
  );
  return launchUrl(uri, mode: LaunchMode.externalApplication);
}

/// "11.0168° N, 76.9558° E".
String chatCoordinates(double latitude, double longitude) {
  String part(double v, String pos, String neg) =>
      '${v.abs().toStringAsFixed(4)}° ${v >= 0 ? pos : neg}';
  return '${part(latitude, 'N', 'S')}, ${part(longitude, 'E', 'W')}';
}

/// A Google plus code ("H6QX+79H", "7JWV+3Q") at the start of a part.
final _plusCode = RegExp(
  r'^[2-9CFGHJMPQRVWX]{4,8}\+[2-9CFGHJMPQRVWX]{2,3}\s*',
  caseSensitive: false,
);

/// [address] without plus codes, which few people recognise, so the place
/// name comes first: "H6QX+79H, Anusham Nagar, Udumalaipettai" ->
/// "Anusham Nagar, Udumalaipettai". Also used for messages sent before
/// the codes were dropped.
String chatPlaceName(String address) => address
    .split(',')
    .map((s) => s.trim().replaceFirst(_plusCode, '').trim())
    .where((s) => s.isNotEmpty)
    .join(', ');

enum _Step { finding, found, serviceOff, denied, deniedForever, failed }

class _LocationSheet extends StatefulWidget {
  const _LocationSheet();

  @override
  State<_LocationSheet> createState() => _LocationSheetState();
}

class _LocationSheetState extends State<_LocationSheet> {
  _Step _step = _Step.finding;
  Position? _position;
  String? _address;

  @override
  void initState() {
    super.initState();
    _locate();
  }

  Future<void> _locate() async {
    setState(() {
      _step = _Step.finding;
      _position = null;
      _address = null;
    });
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        return _set(_Step.serviceOff);
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.deniedForever) {
        return _set(_Step.deniedForever);
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.unableToDetermine) {
        return _set(_Step.denied);
      }

      Position? position;
      try {
        position = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 20),
          ),
        );
      } catch (_) {
        // No fresh fix in time (indoors, weak GPS): use the last known one.
        position = await Geolocator.getLastKnownPosition();
      }
      if (!mounted) return;
      if (position == null) return _set(_Step.failed);
      setState(() {
        _position = position;
        _step = _Step.found;
      });
      _lookUpAddress(position);
    } catch (_) {
      _set(_Step.failed);
    }
  }

  /// Street address for the spot, filled in when found (needs network).
  Future<void> _lookUpAddress(Position position) async {
    try {
      final places = await geo.Geocoding().placemarkFromCoordinates(
        position.latitude,
        position.longitude,
      );
      if (places.isEmpty || !mounted) return;
      final pl = places.first;
      final street = (pl.street ?? '').trim();
      // On Android "street" is usually the whole address line already
      // ("12, Gandhi Rd, Udumalpet, Tamil Nadu 642126, India").
      final fullLine = ','.allMatches(street).length >= 2;
      final parts = <String>[];
      for (final s in fullLine
          ? [street]
          : [
              pl.name,
              street,
              pl.subLocality,
              pl.locality,
              pl.administrativeArea,
              pl.postalCode,
            ]) {
        final t = (s ?? '').trim();
        // Skip blanks and bare plus-codes like "7JWV+3Q".
        if (t.isEmpty || RegExp(r'^\w{4}\+\w{2,3}$').hasMatch(t)) continue;
        final low = t.toLowerCase();
        // Skip a part another part already says ("1600" inside
        // "1600 Amphitheatre Pkwy"); a longer part replaces a shorter one.
        if (parts.any((p) => p.toLowerCase().contains(low))) continue;
        parts.removeWhere((p) => low.contains(p.toLowerCase()));
        parts.add(t);
      }
      final address = chatPlaceName(parts.join(', '));
      if (address.isNotEmpty) setState(() => _address = address);
    } catch (_) {
      // Coordinates alone are fine.
    }
  }

  void _set(_Step step) {
    if (mounted) setState(() => _step = step);
  }

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    final pos = _position;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Share location', style: SoftText.title(p, size: 19)),
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: SizedBox(
                height: 170,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ChatMapPreview(
                      seed: pos == null
                          ? 0
                          : (pos.latitude * 1000 + pos.longitude * 1000)
                              .round(),
                      showPin: pos != null,
                    ),
                    if (_step == _Step.finding)
                      Container(
                        color: Colors.white.withValues(alpha: 0.55),
                        alignment: Alignment.center,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SizedBox(
                              width: 28,
                              height: 28,
                              child:
                                  CircularProgressIndicator(strokeWidth: 2.5),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              'Finding your location…',
                              style: SoftText.caption(p, size: 13)
                                  .copyWith(color: p.inkSoft),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
            ..._details(p, pos),
          ],
        ),
      ),
    );
  }

  List<Widget> _details(SoftPalette p, Position? pos) {
    Widget problem(
      String title,
      String message,
      String action,
      VoidCallback onTap,
    ) =>
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: SoftText.heading(p, size: 15)),
            const SizedBox(height: 4),
            Text(message, style: SoftText.caption(p, size: 13)),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: SoftPillButton(
                    label: 'Try again',
                    variant: SoftPillVariant.outline,
                    height: 46,
                    onPressed: _locate,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: SoftPillButton(
                    label: action,
                    height: 46,
                    onPressed: onTap,
                  ),
                ),
              ],
            ),
          ],
        );

    switch (_step) {
      case _Step.finding:
        return [
          Text(
            'Make sure location is on. This can take a few seconds.',
            style: SoftText.caption(p, size: 13),
          ),
        ];
      case _Step.serviceOff:
        return [
          problem(
            'Location is turned off',
            'Turn on location in your phone settings to share where you are.',
            'Turn on',
            Geolocator.openLocationSettings,
          ),
        ];
      case _Step.denied:
        return [
          problem(
            'Location permission needed',
            'Allow PowerCA to use your location to share it in this chat.',
            'Allow',
            _locate,
          ),
        ];
      case _Step.deniedForever:
        return [
          problem(
            'Location permission is blocked',
            'Open the app settings and allow location for PowerCA.',
            'Open settings',
            Geolocator.openAppSettings,
          ),
        ];
      case _Step.failed:
        return [
          problem(
            "Couldn't find your location",
            'Move near a window or outdoors and try again.',
            'Try again',
            _locate,
          ),
        ];
      case _Step.found:
        final accuracy = pos!.accuracy;
        return [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: const Color(0xFFE03131).withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.my_location_rounded,
                  color: Color(0xFFE03131),
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Your current location',
                      style: SoftText.heading(p, size: 15),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _address ?? chatCoordinates(pos.latitude, pos.longitude),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: SoftText.caption(p, size: 13),
                    ),
                    if (accuracy > 0) ...[
                      const SizedBox(height: 2),
                      Text(
                        'Accurate to ${accuracy.round()} m',
                        style: SoftText.caption(p, size: 12)
                            .copyWith(color: p.muted),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          SoftPillButton(
            label: 'Send this location',
            icon: Icons.send_rounded,
            height: 50,
            onPressed: () => Navigator.pop<ChatLocationPick>(
              context,
              (
                latitude: pos.latitude,
                longitude: pos.longitude,
                address: _address,
              ),
            ),
          ),
        ];
    }
  }
}

/// A drawn street-map look with a red pin in the middle. Not a real map
/// (that needs a maps API key); tapping the message opens the real one.
class ChatMapPreview extends StatelessWidget {
  /// Varies the drawn streets so different places don't look identical.
  final int seed;
  final bool showPin;

  const ChatMapPreview({super.key, this.seed = 0, this.showPin = true});

  @override
  Widget build(BuildContext context) {
    final dark = SoftPalette.of(context).isDark;
    return Stack(
      fit: StackFit.expand,
      children: [
        CustomPaint(painter: _MapPainter(seed: seed, dark: dark)),
        if (showPin)
          const Align(
            alignment: Alignment(0, -0.15),
            child: Icon(
              Icons.location_on_rounded,
              size: 44,
              color: Color(0xFFE03131),
              shadows: [
                Shadow(
                  color: Colors.black26,
                  blurRadius: 6,
                  offset: Offset(0, 2),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _MapPainter extends CustomPainter {
  final int seed;
  final bool dark;
  _MapPainter({required this.seed, required this.dark});

  @override
  void paint(Canvas canvas, Size size) {
    final rnd = math.Random(seed);
    final land = dark ? const Color(0xFF1E2A36) : const Color(0xFFEEF1E8);
    final block = dark ? const Color(0xFF243444) : const Color(0xFFE2E7DA);
    final park = dark ? const Color(0xFF1F3A2C) : const Color(0xFFD3EBCB);
    final water = dark ? const Color(0xFF17344F) : const Color(0xFFC6DDF5);
    final road = dark ? const Color(0xFF3A4C5E) : Colors.white;
    final major = dark ? const Color(0xFF5A6B4A) : const Color(0xFFFFE8A3);

    canvas.drawRect(Offset.zero & size, Paint()..color = land);

    // City blocks
    final bp = Paint()..color = block;
    for (var i = 0; i < 14; i++) {
      final w = 30 + rnd.nextDouble() * 60;
      final h = 20 + rnd.nextDouble() * 40;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            rnd.nextDouble() * size.width,
            rnd.nextDouble() * size.height,
            w,
            h,
          ),
          const Radius.circular(3),
        ),
        bp,
      );
    }
    // A park and some water
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(
          size.width * (0.05 + rnd.nextDouble() * 0.2),
          size.height * (0.55 + rnd.nextDouble() * 0.2),
          size.width * 0.22,
          size.height * 0.3,
        ),
        const Radius.circular(10),
      ),
      Paint()..color = park,
    );
    final waterPath = Path()
      ..moveTo(size.width * 0.78, 0)
      ..quadraticBezierTo(
        size.width * (0.7 + rnd.nextDouble() * 0.1),
        size.height * 0.5,
        size.width * 0.9,
        size.height,
      )
      ..lineTo(size.width, size.height)
      ..lineTo(size.width, 0)
      ..close();
    canvas.drawPath(waterPath, Paint()..color = water);

    // Streets
    final rp = Paint()
      ..color = road
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 4; i++) {
      final y = size.height * (0.15 + i * 0.25 + rnd.nextDouble() * 0.06);
      canvas.drawLine(
        Offset(-10, y),
        Offset(size.width + 10, y + rnd.nextDouble() * 18 - 9),
        rp,
      );
    }
    for (var i = 0; i < 5; i++) {
      final x = size.width * (0.08 + i * 0.2 + rnd.nextDouble() * 0.05);
      canvas.drawLine(
        Offset(x, -10),
        Offset(x + rnd.nextDouble() * 24 - 12, size.height + 10),
        rp,
      );
    }
    // One main road
    canvas.drawLine(
      Offset(-10, size.height * 0.62),
      Offset(size.width + 10, size.height * 0.38),
      Paint()
        ..color = major
        ..strokeWidth = 10
        ..strokeCap = StrokeCap.round,
    );
    // Soft edge so it reads as a preview tile
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..color = (dark ? Colors.black : AppTheme.primaryColor)
            .withValues(alpha: 0.04),
    );
  }

  @override
  bool shouldRepaint(_MapPainter old) => old.seed != seed || old.dark != dark;
}
