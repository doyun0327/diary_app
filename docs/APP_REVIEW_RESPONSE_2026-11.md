# App Review 대응 (Submission e430e1c8, 2026-11-16)

## 1. Guideline 5.1.1(v) — 결제 전 로그인 강제 (코드 수정 완료)

웹 앱(`PageBy_front/diary`)에서 수정:

- `src/utils/subscription.ts` — 구독 결제 전 Google/Apple 로그인 요구 제거
- `src/utils/aiPackPurchase.ts` — AI 그림 팩 구매 전 로그인 요구(`need_google`) 제거
- `src/utils/diaryAccess.ts` — 구독(Pro) 혜택(월 50회 AI)이 로그인 없이도 이 기기에 적용
- `src/components/NyangTicketSheet.tsx` — 결제 버튼에서 로그인 시트로 보내던 흐름 제거,
  비회원에게 "로그인은 선택이며 다른 기기에서 쓰려면 언제든 로그인" 안내 표시
- `src/i18n/locales/*.json` — `nyangTicket.guestOptionalLogin` 12개 언어 추가

> 웹(pageby.stream)을 배포해야 앱(WebView)에 반영됩니다. 앱 바이너리 재빌드는 필요 없습니다.

## 2. Guideline 3.1.2(c) — EULA 링크 (App Store Connect 메타데이터)

앱 안 구독 화면에는 이미 이용약관(Apple 표준 EULA)·개인정보처리방침 링크, 상품명, 기간, 가격, 자동 갱신 안내가 있습니다.
**모든 현지화(언어)의 앱 설명(Description) 맨 아래**에 아래 문구를 추가하세요.

한국어:

```
이용약관(EULA): https://www.apple.com/legal/internet-services/itunes/dev/stdeula/
개인정보처리방침: https://pageby.stream/privacy.html
```

영어(및 기타 언어 공통으로 사용 가능):

```
Terms of Use (EULA): https://www.apple.com/legal/internet-services/itunes/dev/stdeula/
Privacy Policy: https://pageby.stream/privacy.html
```

App Store Connect > 앱 정보 > **개인정보 처리방침 URL**에도 `https://pageby.stream/privacy.html`이 들어있는지 확인하세요.

## 3. Guideline 2.3.2 — 프로모션 이미지 (App Store Connect)

`docs/app_store_promo/` 에 상품마다 서로 다른 1024×1024 이미지를 만들었습니다 (앱 아이콘과 다름).
App Store Connect > 각 인앱 구입 > **App Store 프로모션** 이미지에 파일명과 같은 상품 ID로 교체 업로드하세요.

| 상품 ID | 파일 |
| --- | --- |
| pageby_monthly | pageby_monthly.png |
| pageby_yearly | pageby_yearly.png |
| pageby_ai_draw_3 / 10 / 20 / 50 | pageby_ai_draw_N.png |
| pageby_churu_1 / 3 / box | pageby_churu_*.png |

App Store에 홍보하지 않는 상품은 프로모션을 끄고 이미지를 삭제해도 됩니다.

## 4. 심사팀 답장 문구 (Resolution Center, 화면 녹화 첨부)

```
Hello,

Thank you for the feedback. We have addressed all issues:

1. Guideline 5.1.1(v): Registration is no longer required to purchase any In-App Purchase.
   Users can subscribe or buy AI drawing packs as a guest, and purchases apply to the device
   immediately. The paywall explains that signing in is optional and can be done anytime
   from the Account menu to use purchases on other devices. Restore Purchases is available
   without signing in.

2. Guideline 3.1.2(c): The App Description in every localization now includes a functional
   link to the Terms of Use (Apple standard EULA) and the Privacy Policy. The in-app
   subscription screen shows the subscription title, length, price, auto-renewal terms,
   and functional links to the Terms of Use and Privacy Policy.

3. Guideline 2.3.2: Each promoted In-App Purchase now has its own unique promotional image
   that represents the product and differs from the app icon.

The attached screen recording shows a guest purchase flow and the Terms/Privacy links.

Thank you.
```

같은 내용을 App Store Connect > App Review 정보 > **메모(Notes)** 에도 넣어 두세요.
