# App Review 대응 (Submission 61694f90, 2026-12-16)

Guideline 5.1.1(i) / 5.1.2(i) — 외부 AI 서비스로 개인정보 전송

## 실제로 보내는 데이터와 받는 곳 (백엔드 코드 기준)

| 받는 곳 | 받는 데이터 | 용도 |
| --- | --- | --- |
| Google — Gemini API, Cloud Translation | 일기 제목·본문, 캐릭터 설명(프로필 성별·연령대) | 일기를 그림 장면 설명으로 요약·번역 |
| Runware (이미지 생성 API) → OpenAI 이미지 모델 `openai:gpt-image@2` | 장면 설명 프롬프트, ‘사진으로 그리기’ 시 첨부 사진 | 그림 생성 |

첨부 사진은 생성 후 서버 임시 폴더(`ai-ref`)에서 삭제됨 (`AiDrawService` `deleteIfInFolder`).

## 수정한 것 (웹 `PageBy_front/diary`)

- `src/components/AiDataConsentModal.tsx` — AI 그림 전 동의 화면 (보내는 정보 / 받는 곳 / 용도 / 거절 시 안내 / 개인정보처리방침 링크, 「동의하고 계속」·「동의 안 함」)
- `src/utils/aiDataConsent.ts` — 동의 저장. **아이폰 앱에서만** 요구 (갤럭시·웹 기존 동작 유지)
- `src/pages/DiaryWritePage.tsx` — AI 버튼(`handleAiDraw`)과 실제 요청 직전(`runAiDraw`) 두 곳에서 동의 없으면 전송하지 않음
- `src/i18n/locales/*.json` — `write.aiConsent.*` 12개 언어
- `public/privacy.html` — 12개 언어 모두 5절(AI 그림)에 업체·데이터·용도·동의·보호 수준, 8절(처리 위탁)에 외부 AI 서비스 항목 추가, 날짜 2026-12-16

> 웹 배포만으로 앱에 반영됨 (앱 재빌드 불필요). 웹을 배포한 뒤 답장하세요.

## 제출 전 확인

- App Store Connect > 앱 개인정보(App Privacy): 「사용자 콘텐츠(기타 사용자 콘텐츠, 사진)」를 수집하고 「앱 기능」 목적으로 쓴다고 신고되어 있는지
- 각 업체 약관이 개인정보처리방침의 "동등 이상의 보호" 문장과 맞는지 (Google Gemini API 약관, OpenAI 데이터 처리 약관, Runware 약관)

## 심사팀 답장 (Resolution Center, 화면 녹화 첨부)

```
Hello,

Thank you for the review. PageBy does send user data to third-party AI services when the user creates an AI drawing, and we have updated the app and the privacy policy as follows.

1. What data is sent
   - The diary title and text the user wrote
   - A short character description based on the gender and age group in the user's profile
   - Only if the user chooses "Draw from photo": the photo the user attaches

2. Who the data is sent to (through PageBy's server)
   - Google (Gemini API, Cloud Translation): summarizes and translates the diary text into a scene description
   - Runware (image generation API) and OpenAI's image model (GPT Image), called through Runware: creates the drawing from the scene description and the attached photo
   The attached photo is deleted from our server after the drawing is created. The data is used only to create the requested drawing; we do not sell it or use it for advertising.

3. Permission before sharing
   Before the first AI drawing, the app now shows a consent screen that explains what data is sent, who receives it, and how it is used, with "Agree and continue" and "Don't agree" buttons and a link to the privacy policy. Nothing is sent to any AI service unless the user agrees. Users who decline can keep using the diary.

4. Privacy policy
   The privacy policy (https://pageby.stream/privacy.html, sections 5 and 8) now identifies the data collected, how it is collected, all uses of that data, each third-party AI service it is shared with, and confirms that these providers offer the same or equal protection.

The attached screen recording shows the consent screen appearing when the user taps the AI drawing button, and the updated privacy policy.

Thank you.
```

같은 내용을 App Store Connect > App Review 정보 > 메모(Notes)에도 넣어 두세요.

## 화면 녹화 순서

1. 앱 새로 설치(또는 동의 전 상태) → 일기 쓰기 → AI 그림 버튼
2. 동의 화면 전체가 보이게 스크롤 → 「개인정보처리방침에서 자세히 보기」 눌러 5절 확인
3. 「동의 안 함」 → 아무 것도 생성되지 않음
4. 다시 AI 버튼 → 「동의하고 계속」 → 그림 생성
