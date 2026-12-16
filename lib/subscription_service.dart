import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:purchases_flutter/purchases_flutter.dart';

import 'subscription_config.dart';
import 'webview_host.dart';

class SubscriptionService {
  SubscriptionService._();
  static final SubscriptionService instance = SubscriptionService._();

  var _configured = false;
  final ValueNotifier<bool> activeNotifier = ValueNotifier(false);

  /// 이 설치에서 새 지급 흐름(거래 ID)이 시작된 시각.
  /// 이전 결제는 예전 방식으로 이미 지급됐으므로 재확인 대상에서 뺀다 (중복 지급 방지).
  DateTime? _aiPackReconcileSince;
  static const _aiPackSinceFileName = 'ai_pack_reconcile_since.txt';

  Future<void> init() async {
    if (_configured) return;
    if (kIsWeb) return;
    // 결제보다 먼저 기준 시각을 확정해 둔다 (아이폰 전용 기능)
    if (Platform.isIOS) await _loadAiPackReconcileSince();

    final testKey = SubscriptionConfig.testStoreApiKey.trim();
    final useTestStore =
        kDebugMode && Platform.isIOS && testKey.startsWith('test_');
    final apiKey = useTestStore
        ? testKey
        : Platform.isIOS
            ? SubscriptionConfig.appleApiKey
            : SubscriptionConfig.googleApiKey;
    if (useTestStore) {
      debugPrint(
        '[subscription] RevenueCat Test Store (debug only). '
        '결제 시트는 Apple이 아니라 테스트 모달입니다.',
      );
    }

    if (apiKey.contains('REPLACE_ME')) {
      debugPrint(
        '[subscription] RevenueCat API key not set. '
        'See docs/REVENUECAT_SETUP.md',
      );
      return;
    }

    await Purchases.setLogLevel(kDebugMode ? LogLevel.debug : LogLevel.info);
    final config = PurchasesConfiguration(apiKey);
    try {
      await Purchases.configure(config);
      _configured = true;
    } catch (e, st) {
      debugPrint('[subscription] configure failed: $e\n$st');
      return;
    }

    Purchases.addCustomerInfoUpdateListener((info) {
      unawaited(_pushStatus(info));
      // 승인 대기(구입 요청)·중단된 결제가 나중에 완료된 경우에도 티켓 지급 (아이폰 전용)
      if (Platform.isIOS) unawaited(_dispatchAiPackTransactions(info));
    });

    try {
      final info = await Purchases.getCustomerInfo();
      await _pushStatus(info);
    } catch (e, st) {
      debugPrint('[subscription] getCustomerInfo failed: $e\n$st');
    }
  }

  Future<void> identify(String userId) async {
    if (!_configured || userId.trim().isEmpty) return;
    try {
      final result = await Purchases.logIn(userId.trim());
      await _pushStatus(result.customerInfo);
    } catch (e, st) {
      debugPrint('[subscription] identify failed: $e\n$st');
    }
  }

  Future<void> syncToWeb() async {
    // 초기화 전 false 푸시는 웹의 기존 Pro 상태를 지워 버림 → 무시
    if (!_configured) {
      debugPrint('[subscription] sync skipped (not configured yet)');
      return;
    }
    try {
      final info = await Purchases.getCustomerInfo();
      await _pushStatus(info);
    } catch (e, st) {
      debugPrint('[subscription] sync failed: $e\n$st');
    }
  }

  Future<void> purchaseSubscription({String? productId}) async {
    if (!_configured) {
      throw PlatformException(
        code: 'not_configured',
        message: 'RevenueCat is not configured',
      );
    }

    final wantId = (productId == null || productId.trim().isEmpty)
        ? SubscriptionConfig.monthlyProductId
        : productId.trim();

    // 이미 활성 구독이면 Play "이미 가입됨" 시트 대신 Pro만 동기화
    if (await _refreshAndPushIfPremium(reason: 'pre-purchase')) {
      return;
    }

    final offerings = await Purchases.getOfferings();
    final current = offerings.current;
    Package? package;
    if (current != null) {
      for (final p in current.availablePackages) {
        if (p.storeProduct.identifier == wantId ||
            p.storeProduct.identifier.startsWith('$wantId:')) {
          package = p;
          break;
        }
      }
      if (package == null) {
        if (wantId == SubscriptionConfig.yearlyProductId) {
          package = current.annual;
        } else if (wantId == SubscriptionConfig.monthlyProductId) {
          package = current.monthly;
        }
      }
      if (package == null && current.availablePackages.isNotEmpty) {
        package = current.availablePackages.first;
      }
    }

    if (package == null) {
      throw PlatformException(
        code: 'no_package',
        message:
            'No subscription package found for $wantId in RevenueCat offerings',
      );
    }

    try {
      final result = await Purchases.purchase(PurchaseParams.package(package));
      await _applyPurchasedInfo(result.customerInfo);
      if (!_isPremium(result.customerInfo)) {
        // 결제 성공인데 entitlement 지연이면 Play 기준 Pro 강제 반영
        await _forceProToWeb(info: result.customerInfo);
      }
    } catch (e, st) {
      final code = _safeErrorCode(e);
      final alreadyOwned = code == PurchasesErrorCode.productAlreadyPurchasedError ||
          _looksLikeAlreadyOwned(e);
      final cancelled = code == PurchasesErrorCode.purchaseCancelledError;

      debugPrint(
        '[subscription] purchase error code=$code alreadyOwned=$alreadyOwned '
        'cancelled=$cancelled: $e\n$st',
      );

      // Play "이미 가입" 시트를 닫으면 대개 purchaseCancelled 로 떨어짐 → 반드시 동기화.
      if (alreadyOwned || cancelled) {
        final ok = await _syncOwnedSubscription(
          forceEvenWithoutRc: alreadyOwned,
        );
        if (ok) return;
        if (cancelled) return;
      }

      // 그 외 오류도 한 번 동기화 시도 (스토어엔 있는데 RC만 늦은 경우)
      final recovered = await _syncOwnedSubscription(forceEvenWithoutRc: false);
      if (recovered) return;
      rethrow;
    }
  }

  /// 하위 호환
  Future<void> purchaseMonthly() => purchaseSubscription();

  /// 츄르·AI 팩·구독 스토어 가격 조회 (현지 통화 priceString)
  Future<void> fetchTipProducts() async {
    if (!_configured) {
      await WebViewHost.instance.dispatchTipProducts(products: const []);
      return;
    }

    final Map<String, Map<String, String>> byId = {};

    void putProduct(StoreProduct product) {
      byId[product.identifier] = {
        'productId': product.identifier,
        'priceString': product.priceString,
        'currencyCode': product.currencyCode,
        // 숫자 가격 (현지 통화). 웹에서 연간 할인율 계산에 사용
        'price': product.price.toString(),
      };
    }

    bool wantPrice(String id) {
      return SubscriptionConfig.isTipProduct(id) ||
          SubscriptionConfig.isAiPackProduct(id) ||
          SubscriptionConfig.isSubscriptionProduct(id);
    }

    // Offering 캐시에 묶인 StoreProduct 가격이 늦을 수 있음.
    // 구독은 Offering 갱신이 비교적 잘 되고, AI 팩·츄르는 Offering에만 있으면
    // getProducts 를 건너뛰어 Play Console 신가격이 앱에 안 보이던 경우가 있음.
    try {
      await Purchases.syncAttributesAndOfferingsIfNeeded();
    } catch (e, st) {
      debugPrint('[iap] syncAttributesAndOfferingsIfNeeded failed: $e\n$st');
    }

    try {
      final offerings = await Purchases.getOfferings();
      for (final offering in offerings.all.values) {
        for (final package in offering.availablePackages) {
          final product = package.storeProduct;
          if (!wantPrice(product.identifier)) continue;
          putProduct(product);
        }
      }
    } catch (e, st) {
      debugPrint('[iap] offerings price lookup failed: $e\n$st');
    }

    // 소모성(AI 팩·츄르)은 항상 Play Billing 재조회로 Offering 값을 덮어쓴다.
    final consumableIds = <String>[
      ...SubscriptionConfig.tipProductIds,
      ...SubscriptionConfig.aiPackProductIds,
    ];
    try {
      final products = await Purchases.getProducts(
        consumableIds,
        productCategory: ProductCategory.nonSubscription,
      );
      for (final product in products) {
        putProduct(product);
      }
      debugPrint(
        '[iap] getProducts(consumable) count=${products.length} '
        'ids=${products.map((p) => '${p.identifier}:${p.priceString}').join(',')}',
      );
    } catch (e, st) {
      debugPrint('[iap] getProducts(consumable) price lookup failed: $e\n$st');
    }

    // 구독도 Offering 미스 시에만 직접 조회 (기존과 동일)
    final hasSub = byId.keys.any(
      (k) => SubscriptionConfig.isSubscriptionProduct(k),
    );
    if (!hasSub) {
      try {
        final products = await Purchases.getProducts(
          SubscriptionConfig.subscriptionProductIds,
          productCategory: ProductCategory.subscription,
        );
        for (final product in products) {
          putProduct(product);
        }
      } catch (e, st) {
        debugPrint('[iap] getProducts(subscription) price lookup failed: $e\n$st');
      }
    }

    // 앱이 기대하는 순서로 정렬 (츄르 → AI팩 → 구독)
    final orderedIds = <String>[
      ...SubscriptionConfig.tipProductIds,
      ...SubscriptionConfig.aiPackProductIds,
      ...SubscriptionConfig.subscriptionProductIds,
    ];
    final ordered = <Map<String, String>>[];
    final used = <String>{};
    for (final id in orderedIds) {
      final exact = byId[id];
      if (exact != null) {
        ordered.add(exact);
        used.add(id);
        continue;
      }
      for (final entry in byId.entries) {
        if (entry.key.startsWith('$id:') && !used.contains(entry.key)) {
          ordered.add({
            'productId': id,
            'priceString': entry.value['priceString'] ?? '',
            'currencyCode': entry.value['currencyCode'] ?? '',
            'price': entry.value['price'] ?? '',
          });
          used.add(entry.key);
          break;
        }
      }
    }
    for (final entry in byId.entries) {
      if (!used.contains(entry.key)) {
        ordered.add(entry.value);
      }
    }

    debugPrint('[iap] store prices for web: $ordered');
    await WebViewHost.instance.dispatchTipProducts(products: ordered);
  }

  Future<DateTime> _loadAiPackReconcileSince() async {
    final cached = _aiPackReconcileSince;
    if (cached != null) return cached;
    final now = DateTime.now().toUtc();
    try {
      final dir = await getApplicationSupportDirectory();
      final file = File('${dir.path}/$_aiPackSinceFileName');
      if (await file.exists()) {
        final saved = DateTime.tryParse((await file.readAsString()).trim());
        if (saved != null) return _aiPackReconcileSince = saved.toUtc();
      }
      await file.create(recursive: true);
      await file.writeAsString(now.toIso8601String());
    } catch (e, st) {
      debugPrint('[iap] reconcile-since load failed: $e\n$st');
    }
    return _aiPackReconcileSince = now;
  }

  /// RevenueCat 기준 AI 팩 거래 (기준 시각 이후만)
  Future<List<Map<String, String>>> _aiPackTransactions(CustomerInfo info) async {
    final since = await _loadAiPackReconcileSince();
    final out = <Map<String, String>>[];
    for (final tx in info.nonSubscriptionTransactions) {
      if (!SubscriptionConfig.isAiPackProduct(tx.productIdentifier)) continue;
      if (tx.transactionIdentifier.trim().isEmpty) continue;
      final at = DateTime.tryParse(tx.purchaseDate)?.toUtc();
      if (at == null || at.isBefore(since)) continue;
      out.add({
        'transactionId': tx.transactionIdentifier,
        'productId': tx.productIdentifier,
        'purchaseDate': tx.purchaseDate,
      });
    }
    return out;
  }

  Future<void> _dispatchAiPackTransactions(CustomerInfo info) async {
    try {
      final list = await _aiPackTransactions(info);
      if (list.isEmpty) return;
      await WebViewHost.instance.dispatchAiPackTransactions(list);
    } catch (e, st) {
      debugPrint('[iap] dispatch ai-pack transactions failed: $e\n$st');
    }
  }

  /// 웹이 준비되면 요청: 지급이 안 됐을 수 있는 AI 팩 거래를 다시 알려 줌.
  /// 서버가 거래 ID로 중복을 막으므로 여러 번 보내도 안전하다.
  Future<void> reconcileAiPacks() async {
    // 갤럭시는 기존 배포 동작 유지
    if (!_configured || !Platform.isIOS) return;
    try {
      final info = await Purchases.getCustomerInfo();
      await _dispatchAiPackTransactions(info);
    } catch (e, st) {
      debugPrint('[iap] reconcileAiPacks failed: $e\n$st');
    }
  }

  Set<String> _txIdsFor(CustomerInfo info, String productId) {
    return info.nonSubscriptionTransactions
        .where((tx) => _consumableMatches(productId, storeId: tx.productIdentifier))
        .map((tx) => tx.transactionIdentifier)
        .where((id) => id.trim().isNotEmpty)
        .toSet();
  }

  /// 결제 직후 새로 생긴 RevenueCat 거래 ID (동기화가 늦으면 몇 번 다시 읽음)
  Future<String?> _newTransactionId(
    String productId,
    Set<String> before,
    CustomerInfo? afterInfo,
  ) async {
    var info = afterInfo;
    for (var attempt = 0; attempt < 4; attempt++) {
      if (info != null) {
        final fresh = _txIdsFor(info, productId).difference(before);
        if (fresh.isNotEmpty) return fresh.first;
      }
      await Future<void>.delayed(Duration(milliseconds: 700 * (attempt + 1)));
      try {
        await Purchases.invalidateCustomerInfoCache();
        info = await Purchases.getCustomerInfo();
      } catch (_) {
        info = null;
      }
    }
    return null;
  }

  /// 츄르·AI 팩 등 소모성 상품 구매 (웹 tipPurchase 채널)
  /// 이미 WebView에 결과를 보냈으면 true.
  Future<bool> purchaseTip(String productId) async {
    if (!_configured) {
      print('[iap] not configured product=$productId');
      await WebViewHost.instance.dispatchTipPurchaseComplete(
        ok: false,
        productId: productId,
        error: 'not_configured',
      );
      return true;
    }
    if (!SubscriptionConfig.isConsumableProduct(productId)) {
      print('[iap] invalid consumable product=$productId');
      await WebViewHost.instance.dispatchTipPurchaseComplete(
        ok: false,
        productId: productId,
        error: 'invalid_product',
      );
      return true;
    }

    // Offering 대시보드 변경 직후 SDK 캐시 갱신
    try {
      await Purchases.syncAttributesAndOfferingsIfNeeded();
      print('[iap] offerings synced product=$productId');
    } catch (e, st) {
      print('[iap] syncAttributesAndOfferingsIfNeeded failed: $e\n$st');
    }

    Package? tipPackage;
    StoreProduct? storeProduct;

    // 1) Offering 우선 (패키지 구매가 안정적)
    try {
      final offerings = await Purchases.getOfferings();
      final availableIds = <String>[];
      for (final offering in offerings.all.values) {
        for (final package in offering.availablePackages) {
          final storeId = package.storeProduct.identifier;
          final pkgId = package.identifier;
          availableIds.add(
            '$storeId(pkg=$pkgId,offering=${offering.identifier})',
          );
          if (_consumableMatches(
            productId,
            storeId: storeId,
            packageId: pkgId,
          )) {
            tipPackage = package;
            storeProduct = package.storeProduct;
            debugPrint(
              '[iap] offerings hit offering=${offering.identifier} '
              'package=$pkgId store=$storeId',
            );
            break;
          }
        }
        if (tipPackage != null) break;
      }
      if (tipPackage == null) {
        debugPrint(
          '[iap] offerings miss product=$productId '
          'current=${offerings.current?.identifier} available=$availableIds',
        );
      }
    } catch (e, st) {
      print('[iap] offerings lookup failed: $e\n$st');
    }

    // 2) 스토어 직접 조회 — 소모성은 nonSubscription 필수
    if (storeProduct == null) {
      for (final category in [
        ProductCategory.nonSubscription,
        ProductCategory.subscription,
      ]) {
        try {
          final products = await Purchases.getProducts(
            [productId],
            productCategory: category,
          );
          debugPrint(
            '[iap] getProducts($category) count=${products.length} '
            'ids=${products.map((p) => p.identifier).toList()}',
          );
          if (products.isNotEmpty) {
            storeProduct = products.firstWhere(
              (p) => _consumableMatches(productId, storeId: p.identifier),
              orElse: () => products.first,
            );
            break;
          }
        } catch (e, st) {
          print('[iap] getProducts($category) failed: $e\n$st');
        }
      }
    }

    if (tipPackage == null && storeProduct == null) {
      print('[iap] product not found: $productId');
      await WebViewHost.instance.dispatchTipPurchaseComplete(
        ok: false,
        productId: productId,
        error: 'no_product',
      );
      return true;
    }

    // 거래 ID·재확인은 아이폰 전용 (갤럭시는 기존 배포 동작 유지)
    final isAiPack =
        Platform.isIOS && SubscriptionConfig.isAiPackProduct(productId);
    var beforeTx = <String>{};
    if (isAiPack) {
      try {
        beforeTx = _txIdsFor(await Purchases.getCustomerInfo(), productId);
      } catch (_) {}
    }

    try {
      PurchaseResult result;
      if (tipPackage != null) {
        debugPrint(
          '[iap] purchase via package ${tipPackage.identifier} '
          '→ ${tipPackage.storeProduct.identifier}',
        );
        result = await Purchases.purchase(PurchaseParams.package(tipPackage));
      } else {
        debugPrint(
          '[iap] purchase via storeProduct ${storeProduct!.identifier}',
        );
        result = await Purchases.purchase(PurchaseParams.storeProduct(storeProduct));
      }
      print('[iap] purchase ok product=$productId');
      String? transactionId;
      if (isAiPack) {
        transactionId =
            await _newTransactionId(productId, beforeTx, result.customerInfo);
        debugPrint('[iap] ai-pack transactionId=$transactionId');
      }
      await WebViewHost.instance.dispatchTipPurchaseComplete(
        ok: true,
        productId: productId,
        transactionId: transactionId,
        // 거래 ID를 아직 못 찾음 → 웹은 바로 지급하지 않고 재확인(reconcile)으로 지급
        pendingReconcile: isAiPack && transactionId == null,
      );
      return true;
    } catch (e, st) {
      final code = _safeErrorCode(e);
      final cancelled = code == PurchasesErrorCode.purchaseCancelledError;
      debugPrint(
        '[iap] purchase error code=$code cancelled=$cancelled: $e\n$st',
      );
      await WebViewHost.instance.dispatchTipPurchaseComplete(
        ok: false,
        cancelled: cancelled,
        productId: productId,
        error: cancelled ? 'cancelled' : (code?.name ?? 'purchase_failed'),
      );
      return true;
    }
  }

  bool _consumableMatches(
    String productId, {
    required String storeId,
    String? packageId,
  }) {
    final want = productId.trim();
    if (want.isEmpty) return false;
    if (storeId == want || storeId.startsWith('$want:')) return true;
    if (packageId != null &&
        (packageId == want || packageId.startsWith('$want:'))) {
      return true;
    }
    if (storeId.contains(want) || (packageId?.contains(want) ?? false)) {
      return true;
    }
    return false;
  }

  Future<void> restore() async {
    if (!_configured) {
      await WebViewHost.instance.dispatchSubscriptionRestoreResult(
        ok: false,
        active: false,
        error: 'not_configured',
      );
      return;
    }
    try {
      await Purchases.syncPurchases();
      var info = await Purchases.restorePurchases();
      await _applyPurchasedInfo(info);
      if (!_isPremium(info)) {
        // 복원 결과가 비어도 스토어 구독이 있으면 아래에서 잡힘
        await _refreshAndPushIfPremium(reason: 'restore-fallback');
        try {
          info = await Purchases.getCustomerInfo();
        } catch (_) {}
      }
      final active = _isPremium(info);
      await WebViewHost.instance.dispatchSubscriptionRestoreResult(
        ok: true,
        active: active,
      );
    } catch (e, st) {
      debugPrint('[subscription] restore failed: $e\n$st');
      await WebViewHost.instance.dispatchSubscriptionRestoreResult(
        ok: false,
        active: false,
        error: _shortRestoreError(e),
      );
    }
  }

  /// 웹 안내용 짧은 실패 이유 (코드·메시지)
  static String _shortRestoreError(Object e) {
    if (e is PlatformException) {
      final code = e.code.trim();
      final msg = (e.message ?? '').trim();
      if (code == 'not_configured') return code;
      if (msg.isNotEmpty) {
        return msg.length > 100 ? '${msg.substring(0, 100)}…' : msg;
      }
      if (code.isNotEmpty) return code;
    }
    var s = e.toString().trim();
    s = s.replaceFirst(RegExp(r'^(Exception|Error):\s*'), '');
    if (s.isEmpty) return 'restore_failed';
    return s.length > 100 ? '${s.substring(0, 100)}…' : s;
  }

  Future<void> _applyPurchasedInfo(CustomerInfo info) async {
    await _pushPurchaseComplete(info);
    await _pushStatus(info);
    try {
      await Purchases.invalidateCustomerInfoCache();
      final refreshed = await Purchases.getCustomerInfo();
      await _pushStatus(refreshed);
    } catch (_) {}
  }

  /// Play/RevenueCat 구독을 다시 읽고 Pro면 웹에 반영.
  /// [forceEvenWithoutRc]: Play가 이미 가입됨을 확정한 경우 RC entitlement가 비어도 Pro 부여.
  Future<bool> _syncOwnedSubscription({required bool forceEvenWithoutRc}) async {
    try {
      await Purchases.syncPurchases();
    } catch (e, st) {
      debugPrint('[subscription] syncPurchases failed: $e\n$st');
    }

    CustomerInfo? info;
    try {
      info = await Purchases.restorePurchases();
      await _applyPurchasedInfo(info);
      if (_isPremium(info)) return true;
    } catch (e, st) {
      debugPrint('[subscription] restore after purchase-exit failed: $e\n$st');
    }

    try {
      await Purchases.invalidateCustomerInfoCache();
      info = await Purchases.getCustomerInfo();
      await _applyPurchasedInfo(info);
      if (_isPremium(info)) return true;
    } catch (e, st) {
      debugPrint('[subscription] getCustomerInfo after purchase-exit failed: $e\n$st');
    }

    // 취소 후에도 만료 전 pageby 기록이 있으면 Pro
    if (info != null && _hasUnexpiredPageby(info)) {
      await _forceProToWeb(info: info);
      return true;
    }

    if (forceEvenWithoutRc) {
      debugPrint('[subscription] Play already-owned → force Pro to web');
      await _forceProToWeb(info: info);
      return true;
    }
    return false;
  }

  bool _hasUnexpiredPageby(CustomerInfo info) {
    if (_isPremium(info)) return true;
    final now = DateTime.now();
    for (final entry in info.allExpirationDates.entries) {
      final id = entry.key;
      if (SubscriptionConfig.isConsumableProduct(id)) continue;
      if (!(id.contains('pageby') ||
          id == SubscriptionConfig.productId ||
          id.contains('premium'))) {
        continue;
      }
      final raw = entry.value;
      if (raw == null || raw.isEmpty) {
        // 만료일 없으면 활성으로 간주
        return true;
      }
      final exp = DateTime.tryParse(raw);
      if (exp != null && exp.isAfter(now)) return true;
    }
    return false;
  }

  Future<bool> _refreshAndPushIfPremium({required String reason}) async {
    try {
      await Purchases.syncPurchases();
    } catch (_) {}
    try {
      await Purchases.invalidateCustomerInfoCache();
      final info = await Purchases.getCustomerInfo();
      if (_isPremium(info)) {
        debugPrint('[subscription] premium found ($reason) — push to web');
        await _applyPurchasedInfo(info);
        return true;
      }
    } catch (e, st) {
      debugPrint('[subscription] refresh ($reason) failed: $e\n$st');
    }
    return false;
  }

  /// RevenueCat entitlement가 비어도 Play가 소유를 확인한 경우 웹 Pro 활성.
  /// iOS는 StoreKit/RevenueCat 확인 없이 Pro를 올리지 않는다 (심사 3.1.1).
  Future<void> _forceProToWeb({CustomerInfo? info}) async {
    if (Platform.isIOS) {
      debugPrint('[subscription] skip force Pro on iOS');
      return;
    }
    final entitlement = info == null ? null : _pickEntitlement(info);
    int? expiresAtMs;
    final expiration = entitlement?.expirationDate;
    if (expiration != null) {
      expiresAtMs = DateTime.tryParse(expiration)?.millisecondsSinceEpoch;
    }
    expiresAtMs ??= DateTime.now()
        .add(const Duration(days: 30))
        .millisecondsSinceEpoch;
    final productId = entitlement?.productIdentifier ??
        (info != null && info.activeSubscriptions.isNotEmpty
            ? info.activeSubscriptions.first
            : SubscriptionConfig.productId);

    activeNotifier.value = true;
    debugPrint(
      '[subscription] force Pro active product=$productId expires=$expiresAtMs',
    );
    await WebViewHost.instance.dispatchSubscriptionPurchaseComplete(
      active: true,
      expiresAtMs: expiresAtMs,
      productId: productId,
    );
    await WebViewHost.instance.dispatchSubscriptionStatus(
      active: true,
      expiresAtMs: expiresAtMs,
      productId: productId,
    );
  }

  PurchasesErrorCode? _safeErrorCode(Object e) {
    if (e is! PlatformException) return null;
    try {
      return PurchasesErrorHelper.getErrorCode(e);
    } catch (_) {
      return null;
    }
  }

  bool _looksLikeAlreadyOwned(Object e) {
    final text = e.toString().toLowerCase();
    if (text.contains('productalreadypurchased') ||
        text.contains('already_purchased') ||
        text.contains('item_already_owned') ||
        text.contains('item already owned') ||
        text.contains('already owned') ||
        text.contains('already subscribed')) {
      return true;
    }
    if (e is PlatformException) {
      final message = (e.message ?? '').toLowerCase();
      final details = '${e.details ?? ''}'.toLowerCase();
      final code = e.code.toLowerCase();
      if (message.contains('already') ||
          details.contains('already') ||
          details.contains('item_already_owned') ||
          code.contains('already')) {
        return true;
      }
      // Google Play BillingResponseCode.ITEM_ALREADY_OWNED == 7
      if (code == '7' || details.contains('responsecode: 7')) {
        return true;
      }
    }
    final raw = e.toString();
    return raw.contains('이미') &&
        (raw.contains('가입') || raw.contains('구독') || raw.contains('구매'));
  }

  /// entitlement `premium` 뿐 아니라 활성 구독/만료 전 구매도 Pro로 인정
  bool _isPremium(CustomerInfo info) {
    final named = info.entitlements.all[SubscriptionConfig.entitlementId];
    if (named?.isActive == true) return true;
    if (info.entitlements.active.isNotEmpty) {
      for (final ent in info.entitlements.active.values) {
        if (!SubscriptionConfig.isConsumableProduct(ent.productIdentifier)) {
          return true;
        }
      }
    }
    if (info.activeSubscriptions.contains(SubscriptionConfig.productId)) {
      return true;
    }
    for (final id in info.activeSubscriptions) {
      if (SubscriptionConfig.isConsumableProduct(id)) continue;
      if (id.contains('pageby') || id.contains('premium')) return true;
    }
    // entitlement 미연결이어도 스토어 구독 만료 전이면 Pro
    final now = DateTime.now();
    for (final entry in info.allExpirationDates.entries) {
      final id = entry.key;
      if (SubscriptionConfig.isConsumableProduct(id)) continue;
      if (!(id.contains('pageby') ||
          id.contains('premium') ||
          id == SubscriptionConfig.productId)) {
        continue;
      }
      final raw = entry.value;
      if (raw == null || raw.isEmpty) continue;
      final exp = DateTime.tryParse(raw);
      if (exp != null && exp.isAfter(now)) return true;
    }
    return false;
  }

  EntitlementInfo? _pickEntitlement(CustomerInfo info) {
    final named = info.entitlements.all[SubscriptionConfig.entitlementId];
    if (named?.isActive == true) return named;
    if (info.entitlements.active.isNotEmpty) {
      return info.entitlements.active.values.first;
    }
    return named;
  }

  Future<void> _pushStatus(CustomerInfo info) async {
    final snapshot = _snapshotFromInfo(info);
    activeNotifier.value = snapshot.active;
    debugPrint(
      '[subscription] push active=${snapshot.active} '
      'product=${snapshot.productId} '
      'subs=${info.activeSubscriptions} '
      'entitlements=${info.entitlements.active.keys.toList()}',
    );
    await _dispatch(
      active: snapshot.active,
      expiresAtMs: snapshot.expiresAtMs,
      productId: snapshot.productId,
    );
  }

  Future<void> _pushPurchaseComplete(CustomerInfo info) async {
    final snapshot = _snapshotFromInfo(info);
    activeNotifier.value = snapshot.active;
    debugPrint(
      '[subscription] purchase complete active=${snapshot.active} '
      'product=${snapshot.productId}',
    );
    await WebViewHost.instance.dispatchSubscriptionPurchaseComplete(
      active: snapshot.active,
      expiresAtMs: snapshot.expiresAtMs,
      productId: snapshot.productId,
    );
  }

  _SubscriptionSnapshot _snapshotFromInfo(CustomerInfo info) {
    final active = _isPremium(info);
    final entitlement = _pickEntitlement(info);
    int? expiresAtMs;
    final expiration = entitlement?.expirationDate;
    if (expiration != null) {
      expiresAtMs = DateTime.tryParse(expiration)?.millisecondsSinceEpoch;
    }
    // 웹은 active=false 이고 expiresAt 이 비어 있으면
    // 다른 계정에서 복사된 premiumUntil 을 유지한다.
    // 지난 시각을 보내야 기기·계정에 남은 Pro 표시를 지운다.
    return _SubscriptionSnapshot(
      active: active,
      expiresAtMs: active ? expiresAtMs : 1,
      productId: active
          ? (entitlement?.productIdentifier ??
              (info.activeSubscriptions.isNotEmpty
                  ? info.activeSubscriptions.first
                  : null))
          : null,
    );
  }

  Future<void> _dispatch({
    required bool active,
    required int? expiresAtMs,
    String? productId,
  }) async {
    activeNotifier.value = active;
    await WebViewHost.instance.dispatchSubscriptionStatus(
      active: active,
      expiresAtMs: expiresAtMs,
      productId: productId,
    );
  }
}

class _SubscriptionSnapshot {
  const _SubscriptionSnapshot({
    required this.active,
    required this.expiresAtMs,
    this.productId,
  });

  final bool active;
  final int? expiresAtMs;
  final String? productId;
}
