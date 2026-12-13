import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:macless/macless.dart';

void _expect(bool condition, String message) {
  if (!condition) {
    stderr.writeln('TEST FAILED: $message');
    exit(1);
  }
}

Future<void> main() async {
  // 1. Test zero-dependency CLI flag parser.
  final parsed = ParsedArgs.parse(
    [
      '--release',
      '-d',
      'ABC123',
      '-D',
      'ENV=dev',
      '-D=API=local',
      '--flavor=staging',
      'extra',
    ],
    valueOptions: {'-d', '--flavor'},
    multiValueOptions: {'-D'},
  );
  _expect(parsed.hasFlag('--release'), '--release flag parsed');
  _expect(parsed.option('-d') == 'ABC123', '-d value parsed');
  _expect(parsed.option('--flavor') == 'staging', '--flavor=staging parsed');
  _expect(
    parsed.multi('-D').length == 2 &&
        parsed.multi('-D')[0] == 'ENV=dev' &&
        parsed.multi('-D')[1] == 'API=local',
    '-D multi-values parsed',
  );
  _expect(parsed.positional.single == 'extra', 'positional argument parsed');

  // 2. Test loading upstream.json from repository hierarchy.
  final manifest = UpstreamManifest.loadFromHierarchy();
  _expect(manifest != null, 'upstream.json found in hierarchy');
  _expect(manifest!.xcross.repo == 'arxdeus/xcross', 'xcross repo verified');
  _expect(manifest.idroid.repo == 'tiann/iDroid', 'idroid repo verified');
  _expect(manifest.idroid.patches.length == 2, '2 iDroid patches registered');

  // 3. Test Flutter pubspec app name resolution.
  final tmp = Directory.systemTemp.createTempSync('macless_test_');
  try {
    File('${tmp.path}${Platform.pathSeparator}pubspec.yaml')
        .writeAsStringSync('name: my_counter_app\nversion: 1.0.0+1\n');
    final appName = XcrossAdapter.readFlutterAppName(tmp.path);
    _expect(appName == 'my_counter_app', 'pubspec name parsed');
  } finally {
    tmp.deleteSync(recursive: true);
  }

  // 4. Test Android 15 MediaStore & loopback socket parsing helpers.
  _expect(
    IDroidAndroidAdapter.sanitizeRemoteFileName(r'C:\builds\My App (1).ipa') ==
        'macless-My_App__1_.ipa',
    'remote filename sanitized',
  );
  const sampleMediaStore = '''
Row: 0 _id=2, _data=/storage/emulated
Row: 1 _id=412, _data=/storage/emulated/0/Download/macless-demo.ipa
''';
  _expect(
    IDroidAndroidAdapter.extractMediaStoreContentUri(
          sampleMediaStore,
          '/storage/emulated/0/Download/macless-demo.ipa',
        ) ==
        'content://media/external/file/412',
    'MediaStore content URI extracted',
  );
  const sampleSs = '''
tcp    LISTEN     0      0      127.0.0.1:27042              0.0.0.0:*
tcp    LISTEN     0      0      [::1]:8021                   *:*
tcp    LISTEN     0      0      0.0.0.0:62078                0.0.0.0:*
''';
  final ports = IDroidAndroidAdapter.parseLoopbackListeningPorts(sampleSs);
  _expect(
    ports.contains(27042) && ports.contains(8021) && !ports.contains(62078),
    'loopback listening ports parsed',
  );

  // 5. Test iDroid 27042 binary panel protocol decoder & encoders.
  final streamBytes = BytesBuilder();
  final idpw = ByteData(16)
    ..setUint32(0, IDroidPanelMagic.power, Endian.little)
    ..setUint32(4, 1, Endian.little)
    ..setUint32(8, 120, Endian.little)
    ..setUint32(12, 0, Endian.little);
  final idsr = ByteData(16)
    ..setUint32(0, IDroidPanelMagic.sensorRate, Endian.little)
    ..setUint32(4, 5, Endian.little)
    ..setUint32(8, 1, Endian.little)
    ..setUint32(12, 0, Endian.little);
  final idfb = ByteData(16)
    ..setUint32(0, IDroidPanelMagic.frame, Endian.little)
    ..setUint32(4, 2, Endian.little)
    ..setUint32(8, 2, Endian.little)
    ..setUint32(12, 42, Endian.little);
  streamBytes.add(idpw.buffer.asUint8List());
  streamBytes.add(idsr.buffer.asUint8List());
  streamBytes.add(idfb.buffer.asUint8List());
  // 2x2 RGBA pixels (16 bytes).
  streamBytes.add(Uint8List.fromList([
    10, 20, 30, 255, 40, 50, 60, 255,
    70, 80, 90, 255, 100, 110, 120, 255,
  ]));
  final full = streamBytes.takeBytes();

  // Feed in tiny 7-byte chunks to verify streaming reassembly.
  final decoder = IDroidPanelDecoder();
  final events = <IDroidPanelEvent>[];
  for (var i = 0; i < full.length; i += 7) {
    final end = (i + 7 > full.length) ? full.length : i + 7;
    events.addAll(decoder.addChunk(Uint8List.sublistView(full, i, end)));
  }
  _expect(events.length == 2, 'decoded IDPW + IDFB and skipped IDSR');
  final pwr = events[0] as IDroidPowerEvent;
  _expect(pwr.on && pwr.refreshHz == 120, 'IDPW parsed correctly');
  final frm = events[1] as IDroidFrameEvent;
  _expect(
    frm.width == 2 && frm.height == 2 && frm.seq == 42 && frm.rgba.length == 16,
    'IDFB parsed correctly',
  );

  final wsHalf = encodeWebSocketFrame(frm, halfScale: true);
  final wsHdr = ByteData.sublistView(wsHalf, 0, 16);
  _expect(
    wsHdr.getUint32(0, Endian.little) == MaclessRelayMagic.wsRgba &&
        wsHdr.getUint32(4, Endian.little) == 1 &&
        wsHdr.getUint32(8, Endian.little) == 1 &&
        wsHdr.getUint32(12, Endian.little) == 42 &&
        wsHalf.length == 20 &&
        wsHalf[16] == 10 &&
        wsHalf[19] == 255,
    'half-scale WebSocket RGBA frame encoded correctly',
  );

  // 6. Test Turbo JPEG MaclessRelay decoder & IDNP packet.
  final relayStream = BytesBuilder();
  final mpwr = ByteData(16)
    ..setUint32(0, MaclessRelayMagic.power, Endian.little)
    ..setUint32(4, 1, Endian.little)
    ..setUint32(8, 120, Endian.little)
    ..setUint32(12, 0, Endian.little);
  final mjpg = ByteData(16)
    ..setUint32(0, MaclessRelayMagic.jpeg, Endian.little)
    ..setUint32(4, 585, Endian.little)
    ..setUint32(8, 1266, Endian.little)
    ..setUint32(12, 4, Endian.little);
  relayStream.add(mpwr.buffer.asUint8List());
  relayStream.add(mjpg.buffer.asUint8List());
  relayStream.add(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]));
  final relayBytes = relayStream.takeBytes();
  final relayDecoder = MaclessRelayDecoder();
  final relayEvents = <IDroidPanelEvent>[];
  for (var i = 0; i < relayBytes.length; i += 5) {
    final end = (i + 5 > relayBytes.length) ? relayBytes.length : i + 5;
    relayEvents.addAll(relayDecoder.addChunk(Uint8List.sublistView(relayBytes, i, end)));
  }
  _expect(relayEvents.length == 2, 'decoded MPWR + MJPG from relay stream');
  final jFrm = relayEvents[1] as IDroidJpegFrameEvent;
  _expect(
    jFrm.width == 585 && jFrm.height == 1266 && jFrm.jpeg.length == 4,
    'MJPG frame decoded correctly',
  );
  final wsJpeg = encodeWebSocketJpegFrame(jFrm);
  _expect(
    wsJpeg.length == 20 &&
        ByteData.sublistView(wsJpeg, 0, 16).getUint32(0, Endian.little) ==
            MaclessRelayMagic.jpeg,
    'WebSocket MJPG packet encoded correctly',
  );
  final idnp = encodeNoPicturesPacket();
  _expect(
    idnp.length == 20 &&
        ByteData.sublistView(idnp).getUint32(0, Endian.little) ==
            IDroidPanelMagic.noPictures &&
        ByteData.sublistView(idnp).getUint32(4, Endian.little) == 1,
    'IDNP no-pictures packet encoded correctly',
  );

  final touchPkt = encodeTouchPacket(phase: IDroidTouchPhase.down, x: 0.5, y: 0.25);
  final touchBd = ByteData.sublistView(touchPkt);
  _expect(
    touchPkt.length == 20 &&
        touchBd.getUint32(0, Endian.little) == IDroidPanelMagic.touch &&
        touchBd.getUint32(8, Endian.little) == 0 &&
        (touchBd.getFloat32(12, Endian.little) - 0.5).abs() < 1e-6,
    'IDTC touch packet encoded correctly',
  );

  final keyPkt = encodeKeyPacket(
    usagePage: IDroidConsumerKey.usagePage,
    usage: IDroidConsumerKey.power,
    down: true,
  );
  final keyBd = ByteData.sublistView(keyPkt);
  _expect(
    keyPkt.length == 20 &&
        keyBd.getUint32(0, Endian.little) == IDroidPanelMagic.key &&
        keyBd.getUint32(4, Endian.little) == 0x0C &&
        keyBd.getUint32(8, Endian.little) == 0x30 &&
        keyBd.getUint32(12, Endian.little) == 1,
    'IDKY key packet encoded correctly',
  );

  // 7. Test Mach-O LC_LOAD_DYLIB injection (valid + idempotent).
  final fakeMacho = Uint8List(4096);
  final fakeBd = ByteData.sublistView(fakeMacho);
  fakeBd.setUint32(0, 0xFEEDFACF, Endian.little); // MH_MAGIC_64
  fakeBd.setUint32(4, 0x0100000C, Endian.little); // CPU_TYPE_ARM64
  fakeBd.setUint32(16, 1, Endian.little); // ncmds = 1 (LC_SEGMENT_64)
  fakeBd.setUint32(20, 152, Endian.little); // sizeofcmds = 72 + 80 (1 section)
  // LC_SEGMENT_64 at offset 32
  fakeBd.setUint32(32, 0x19, Endian.little);
  fakeBd.setUint32(36, 152, Endian.little);
  fakeBd.setUint32(32 + 64, 1, Endian.little); // nsects = 1
  // section_64 at offset 104: size=16 (at +40), offset=2048 (at +48)
  fakeBd.setUint64(104 + 40, 16, Endian.little);
  fakeBd.setUint32(104 + 48, 2048, Endian.little);

  final injected = MachOInjector.injectLoadDylib(
    fakeMacho,
    DebugShimInjector.dylibInstallName,
  );
  final dylibs = MachOInjector.listLoadDylibs(injected);
  _expect(
    dylibs.length == 1 && dylibs.first == '@rpath/libMaclessDebugShim.dylib',
    'LC_LOAD_DYLIB injected into ARM64 Mach-O header',
  );
  final injectedAgain = MachOInjector.injectLoadDylib(
    injected,
    DebugShimInjector.dylibInstallName,
  );
  _expect(
    MachOInjector.listLoadDylibs(injectedAgain).length == 1,
    'LC_LOAD_DYLIB injection is idempotent',
  );

  // 8. Test pure-Dart IpaPackager CRC-32 and ZIP packaging with POSIX exec bits.
  _expect(
    IpaPackager.crc32(Uint8List.fromList(utf8.encode('123456789'))) == 0xCBF43926,
    'IEEE 802.3 CRC-32 matches standard test vector',
  );
  final zipTmp = Directory.systemTemp.createTempSync('macless_ipa_test_');
  try {
    final appDir = Directory('${zipTmp.path}${Platform.pathSeparator}demo.app')
      ..createSync(recursive: true);
    File('${appDir.path}${Platform.pathSeparator}Runner')
        .writeAsBytesSync(injected);
    File('${appDir.path}${Platform.pathSeparator}Info.plist')
        .writeAsStringSync('<plist><dict><key>CFBundleExecutable</key><string>Runner</string></dict></plist>');
    final ipaOut = '${zipTmp.path}${Platform.pathSeparator}demo.ipa';
    await IpaPackager.packageAppBundle(
      appDir: appDir,
      outputIpaPath: ipaOut,
    );
    final zipBytes = File(ipaOut).readAsBytesSync();
    _expect(
      zipBytes.length > 64 &&
          ByteData.sublistView(zipBytes).getUint32(0, Endian.little) == 0x04034B50 &&
          ByteData.sublistView(zipBytes, zipBytes.length - 22).getUint32(0, Endian.little) == 0x06054B50,
      'pure-Dart IpaPackager writes valid ZIP local header + EOCD',
    );
  } finally {
    zipTmp.deleteSync(recursive: true);
  }

  // 9. Test DebugShimInjector source generation.
  _expect(
    DebugShimInjector.shimSource(vmServicePort: 9999)
        .contains('--vm-service-port=9999'),
    'DebugShimInjector embeds custom VM service port',
  );

  stdout.writeln('All Macless tests passed!');
}
