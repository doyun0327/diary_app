import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';

/// 웹에서 로그인 요청이 오면 Flutter 화면에서 처리하기 위한 신호
final ValueNotifier<int> googleSignInRequests = ValueNotifier<int>(0);

void enqueueNativeGoogleSignIn() {
  googleSignInRequests.value++;
}

/// 백엔드 `auth.google.client-ids` / VITE_GOOGLE_CLIENT_ID 와 같아야 idToken audience 가 맞음
const kGoogleWebClientId =
    '511504695762-a5ldsnm5evd835k4vkdo02peon5c2b3j.apps.googleusercontent.com';

const _kGoogleScopes = ['email', 'profile'];

/// google_sign_in 7.x: 싱글턴 + initialize() 는 앱 실행 중 1회만.
/// (6.x 의 iOS 플러그인은 UIScene 미지원이라 iPad 에서 계정창이 안 뜨던 문제로 7.x 사용)
GoogleSignIn get googleSignIn => GoogleSignIn.instance;
Future<void>? _initFuture;

Future<void> _ensureGoogleSignInInitialized() {
  return _initFuture ??= googleSignIn
      .initialize(serverClientId: kGoogleWebClientId)
      .catchError((Object e) {
    // 실패 시 다음 시도에서 다시 초기화
    _initFuture = null;
    throw e;
  });
}

String friendlyGoogleError(Object e) {
  if (e is GoogleSignInException) {
    switch (e.code) {
      case GoogleSignInExceptionCode.canceled:
        return 'cancelled';
      case GoogleSignInExceptionCode.clientConfigurationError:
        return 'developer_error:client_config';
      case GoogleSignInExceptionCode.providerConfigurationError:
        return 'developer_error:provider_config';
      case GoogleSignInExceptionCode.uiUnavailable:
        return 'developer_error:ui_unavailable';
      default:
        final text = e.description ?? e.toString();
        if (text.toLowerCase().contains('network')) return 'network';
        return text;
    }
  }
  final text = e.toString();
  if (text.contains('TimeoutException')) {
    return 'timeout';
  }
  if (text.contains('no_id_token')) {
    return 'no_id_token';
  }
  return text;
}

/// 화면에 보여줄 원본 오류 문자열 (디버깅용)
String googleErrorDebugDump(Object e) {
  final text = e.toString();
  if (text.length <= 400) return text;
  return '${text.substring(0, 400)}…';
}

/// 성공 시 idToken, 취소 시 null. 실패는 throw.
Future<String?> obtainGoogleIdToken() async {
  debugPrint('[google] native sign-in start');
  await _ensureGoogleSignInInitialized();
  // 이전 실패 세션이 남아 있으면 같은 오류가 반복될 수 있어 정리
  try {
    await googleSignIn.signOut();
  } catch (_) {}

  final GoogleSignInAccount account;
  try {
    account = await googleSignIn
        .authenticate(scopeHint: _kGoogleScopes)
        .timeout(const Duration(seconds: 40));
  } on GoogleSignInException catch (e) {
    if (e.code == GoogleSignInExceptionCode.canceled) {
      debugPrint('[google] cancelled');
      return null;
    }
    rethrow;
  }

  final idToken = account.authentication.idToken;
  if (idToken == null || idToken.isEmpty) {
    debugPrint('[google] missing idToken (check Web client id / SHA-1)');
    throw StateError('no_id_token');
  }
  debugPrint('[google] idToken length=${idToken.length}');
  return idToken;
}

Future<void> nativeGoogleSignOut() async {
  try {
    await _ensureGoogleSignInInitialized();
    await googleSignIn.signOut();
  } catch (e) {
    debugPrint('native Google sign-out failed: $e');
  }
}
