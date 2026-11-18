/// م346 — **هويةُ الجهاز الفيزيائيّ لمقاعد الاشتراك**
///
/// ## بلاغُ المالك (2026-09-04)
///
/// «لو ثبتت التطبيق على جهازين ورجعت حذفته وثبته أو سجلت خروج من واحد ورجعت
/// دخلت من جديد عم يحسب حساب جهاز تالت … تعتبر نفس الأجهزة ولا قبل غيرها
/// حتى يتم إعادة التعيين من لوحة التحكم».
///
/// ## الجذرُ المقيس
///
/// هويةُ المقعد عند الخادم كانت `device_id` — معرّفُ **تنصيب** يُولَّد عشوائياً
/// ويُحفظ في مجلد بيانات التطبيق (`local_db.dart` + الملفُّ الجانبيُّ م192/أ).
/// يموت مع حذف التطبيق، فإعادةُ التثبيت = جهازٌ جديدٌ في عدِّ الخادم.
///
/// ## التصميم
///
/// * **معرّفُ التنصيب يبقى كما هو** — فهو فاصلُ التعادل في HLC وجزءٌ من
///   `op_id` (تدقيقُ م214)، ويجب أن يختلف بين تنصيبَين ولو على جهازٍ واحد.
/// * **هويةُ المقعد** تُشتقّ من بصمةٍ ثابتةٍ للجهاز الفيزيائيّ:
///   - أندرويد: `Settings.Secure.ANDROID_ID` — ثابتٌ عبر الحذف وإعادة التثبيت
///     لنفس مفتاح التوقيع (منذ Android 8)، ويتغيّر بالمسح المصنعيّ فقط.
///   - ويندوز: `MachineGuid` من السجل (`HKLM\SOFTWARE\Microsoft\Cryptography`)
///     — ثابتٌ ما لم يُعَد تثبيتُ النظام.
///   - غيرُهما (لينكس في الاختبارات/CI): `/etc/machine-id` إن وُجد، وإلا لا شيء.
/// * البصمةُ **لا تُرسل خاماً**: تُهشَّر مع معرّف الحساب (`sha256`) — فنفسُ
///   الجهاز مع نفس الحساب ⇒ نفسُ المقعد دائماً؛ وحسابٌ آخر على الجهاز نفسِه
///   ⇒ مقعدٌ مستقلّ؛ والخادمُ لا يرى ANDROID_ID ولا MachineGuid أبداً.
/// * غيابُها (تعذّرُ القراءة) ليس عطلاً: يُحذف المفتاحُ من الحمولة ويعود
///   الخادم إلى هوية التنصيب كما كان — فشلٌ آمنٌ لا حجبٌ.
///
/// ## أثرُه على الخادم (هجرة 0090)
///
/// `verify_license` يطابق المقعد بـ`hw_id` أوّلاً: تنصيبٌ جديدٌ على جهازٍ له
/// مقعدٌ فعّال ⇒ يُعاد استعمالُه بلا مقعدٍ جديد. والخروجُ لا يحرّر المقعد،
/// ولا استصلاحَ آلياً للخامل — التحريرُ من اللوحة فقط (قرارُ المالك).
library;

import 'dart:convert' show utf8;
import 'dart:ffi';
import 'dart:io' show File, Platform, Process;
import 'dart:typed_data' show Uint16List;

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, PlatformException;

/// اسمُ القناة — يطابق حرفياً ما في `MainActivity.kt`.
const String kDeviceChannel = 'dentshine/device';

/// اسمُ الطريقة على القناة.
const String kAndroidIdMethod = 'androidId';

abstract final class HardwareId {
  static String? _raw;
  static bool _resolved = false;

  /// البصمةُ الخام كما قُرئت (للتشخيص المحليّ فقط — لا تُرسل).
  static String? get raw => _raw;

  /// هل جرت محاولةُ القراءة (ولو فشلت)؟
  static bool get resolved => _resolved;

  /// للاختبارات: تثبيتُ بصمةٍ خامٍ (أو `null` لمحاكاة تعذّر القراءة).
  static void debugOverride(String? raw) {
    _raw = (raw == null || raw.trim().isEmpty) ? null : raw.trim();
    _resolved = true;
  }

  /// قراءةُ البصمة مرةً واحدةً عند الإقلاع — أفضلُ جهدٍ بسقفٍ زمنيّ.
  static Future<void> resolve({
    Duration timeout = const Duration(seconds: 2),
  }) async {
    if (_resolved) return;
    try {
      _raw = await _read().timeout(timeout);
    } catch (_) {
      _raw = null; // تعذّرُ القراءة ⇒ بلا بصمة (فشلٌ آمن)
    }
    _resolved = true;
  }

  static Future<String?> _read() async {
    if (Platform.isAndroid) {
      try {
        final v = await const MethodChannel(
          kDeviceChannel,
        ).invokeMethod<String>(kAndroidIdMethod);
        return _clean(v);
      } on PlatformException {
        return null;
      } on MissingPluginException {
        return null;
      }
    }
    if (Platform.isWindows) {
      return _readMachineGuidFfi() ?? await _readMachineGuidRegProcess();
    }
    if (Platform.isLinux) {
      final f = File('/etc/machine-id');
      if (f.existsSync()) return _clean(f.readAsStringSync());
    }
    return null;
  }

  /// Exposed for unit testing the Windows x64/x86 FFI registry reader directly.
  @visibleForTesting
  static String? readMachineGuidFfiForTest() =>
      Platform.isWindows ? _readMachineGuidFfi() : null;

  static String? _readMachineGuidFfi() {
    try {
      final kernel32 = DynamicLibrary.open('kernel32.dll');
      final advapi32 = DynamicLibrary.open('advapi32.dll');

      final getProcessHeap = kernel32
          .lookupFunction<_GetProcessHeapNative, _GetProcessHeapDart>(
            'GetProcessHeap',
          );
      final heapAlloc =
          kernel32.lookupFunction<_HeapAllocNative, _HeapAllocDart>(
            'HeapAlloc',
          );
      final heapFree =
          kernel32.lookupFunction<_HeapFreeNative, _HeapFreeDart>('HeapFree');
      final regGetValueW =
          advapi32.lookupFunction<_RegGetValueWNative, _RegGetValueWDart>(
            'RegGetValueW',
          );

      final heap = getProcessHeap();
      if (heap == nullptr) return null;

      final allocs = <Pointer<Void>>[];
      try {
        Pointer<Uint16> allocUtf16(String s) {
          final units = s.codeUnits;
          final ptr = heapAlloc(heap, _heapZeroMemory, (units.length + 1) * 2);
          if (ptr == nullptr) throw StateError('HeapAlloc failed');
          allocs.add(ptr);
          final u16 = ptr.cast<Uint16>();
          final Uint16List list = u16.asTypedList(units.length + 1);
          list.setRange(0, units.length, units);
          list[units.length] = 0;
          return u16;
        }

        final subKeyPtr = allocUtf16(r'SOFTWARE\Microsoft\Cryptography');
        final valuePtr = allocUtf16('MachineGuid');
        final cbDataVoid = heapAlloc(
          heap,
          _heapZeroMemory,
          sizeOf<Uint32>(),
        );
        if (cbDataVoid == nullptr) return null;
        allocs.add(cbDataVoid);
        final cbDataPtr = cbDataVoid.cast<Uint32>();

        // Sign-extended HKEY_LOCAL_MACHINE ((HKEY)(ULONG_PTR)(LONG)0x80000002)
        // for both Win64 (0xFFFFFFFF80000002) and Win32 (0x80000002).
        final int hklm = 0x80000002.toSigned(32);

        var bufBytes = 512;
        var dataPtr = heapAlloc(heap, _heapZeroMemory, bufBytes);
        if (dataPtr == nullptr) return null;
        allocs.add(dataPtr);

        // Try 64-bit registry view first (handles WOW64 32-bit processes on
        // 64-bit Windows), then fall back to native/same view.
        for (final flags in const [
          _rrfRtRegSz | _rrfSubkeyWow6464Key,
          _rrfRtRegSz,
        ]) {
          cbDataPtr.value = bufBytes;
          var status = regGetValueW(
            hklm,
            subKeyPtr,
            valuePtr,
            flags,
            nullptr,
            dataPtr,
            cbDataPtr,
          );
          if (status == _errorMoreData &&
              cbDataPtr.value > bufBytes &&
              cbDataPtr.value <= 65536) {
            bufBytes = cbDataPtr.value;
            dataPtr = heapAlloc(heap, _heapZeroMemory, bufBytes);
            if (dataPtr == nullptr) return null;
            allocs.add(dataPtr);
            status = regGetValueW(
              hklm,
              subKeyPtr,
              valuePtr,
              flags,
              nullptr,
              dataPtr,
              cbDataPtr,
            );
          }
          if (status == _errorSuccess) {
            final maxUnits = cbDataPtr.value ~/ 2;
            if (maxUnits > 0) {
              final Uint16List units =
                  dataPtr.cast<Uint16>().asTypedList(maxUnits);
              var len = units.indexOf(0);
              if (len < 0) len = maxUnits;
              final cleaned = _clean(String.fromCharCodes(units, 0, len));
              if (cleaned != null) return cleaned;
            }
          }
        }
        return null;
      } finally {
        for (final ptr in allocs) {
          heapFree(heap, 0, ptr);
        }
      }
    } catch (_) {
      return null;
    }
  }

  static Future<String?> _readMachineGuidRegProcess() async {
    final r = await Process.run('reg', [
      'query',
      r'HKLM\SOFTWARE\Microsoft\Cryptography',
      '/v',
      'MachineGuid',
    ]);
    final out = '${r.stdout}';
    final m = RegExp(
      r'MachineGuid\s+REG_SZ\s+([0-9a-fA-F-]{8,})',
    ).firstMatch(out);
    return _clean(m?.group(1));
  }

  static const int _heapZeroMemory = 0x00000008;
  static const int _rrfRtRegSz = 0x00000002;
  static const int _rrfSubkeyWow6464Key = 0x00010000;
  static const int _errorSuccess = 0;
  static const int _errorMoreData = 234;

  static String? _clean(String? v) {
    final s = (v ?? '').trim();
    // قيمٌ معروفةٌ بأنها ليست بصمةً (محاكياتٌ قديمة) ⇒ لا بصمة.
    if (s.isEmpty || s == '9774d56d682e549c' || s == 'unknown') return null;
    return s;
  }

  /// هويةُ المقعد المُرسَلة للخادم: `h` + أوّلُ 24 محرفاً من
  /// `sha256("<البصمة>|<معرّف الحساب>")`. `null` حين لا بصمة.
  ///
  /// حتميّة: نفسُ (البصمة، الحساب) ⇒ نفسُ الناتج دائماً — وهذا جوهرُ المقعد
  /// الثابت. وحسابُ الفراغ يُعامَل كـ`anon` كي لا تتبدّل الهويةُ بين `null`
  /// و`''`.
  static String? seatId(String? uid, {String? raw}) {
    final r = (raw ?? _raw ?? '').trim();
    if (r.isEmpty) return null;
    final u = (uid ?? '').trim().isEmpty ? 'anon' : uid!.trim();
    final h = sha256.convert(utf8.encode('$r|$u')).toString();
    return 'h${h.substring(0, 24)}';
  }
}

typedef _GetProcessHeapNative = Pointer<Void> Function();
typedef _GetProcessHeapDart = Pointer<Void> Function();

typedef _HeapAllocNative = Pointer<Void> Function(
  Pointer<Void> hHeap,
  Uint32 dwFlags,
  Size dwBytes,
);
typedef _HeapAllocDart = Pointer<Void> Function(
  Pointer<Void> hHeap,
  int dwFlags,
  int dwBytes,
);

typedef _HeapFreeNative = Int32 Function(
  Pointer<Void> hHeap,
  Uint32 dwFlags,
  Pointer<Void> lpMem,
);
typedef _HeapFreeDart = int Function(
  Pointer<Void> hHeap,
  int dwFlags,
  Pointer<Void> lpMem,
);

typedef _RegGetValueWNative = Int32 Function(
  IntPtr hkey,
  Pointer<Uint16> lpSubKey,
  Pointer<Uint16> lpValue,
  Uint32 dwFlags,
  Pointer<Uint32> pdwType,
  Pointer<Void> pvData,
  Pointer<Uint32> pcbData,
);
typedef _RegGetValueWDart = int Function(
  int hkey,
  Pointer<Uint16> lpSubKey,
  Pointer<Uint16> lpValue,
  int dwFlags,
  Pointer<Uint32> pdwType,
  Pointer<Void> pvData,
  Pointer<Uint32> pcbData,
);
