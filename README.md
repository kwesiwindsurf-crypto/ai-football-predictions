# ⚽ AI Football Predictions & Live Match Analytics

Automated real-time AI football predictions, match probabilities, live scores, accuracy tracker, and betting analytics powered by deep match data from ESPN and Cloudflare Edge.

---

## 🌐 Live Web Dashboard

You can access the live prediction dashboard directly in your browser:
👉 https://kwesiwindsurf-crypto.github.io/ai-football-predictions

### 📊 Features on the Web Dashboard:
* 🎯 **Win Rate & Scorecard**: Overall record is wins + losses only, with accuracy calculated as wins ÷ decided bets. Pending, live, and ungraded fixtures are excluded.
* 🏆 **Global Competitions**: UEFA Champions League, UEFA Europa League, UEFA Conference League, English Premier League, Spanish La Liga, Italian Serie A, German Bundesliga, French Ligue 1, and global tournaments.
* 🤖 **AI Match Probability Distribution**: 1X2 win probabilities (`Home %`, `Draw %`, `Away %`) and tailored betting recommendations (e.g. *Over 1.5 Goals*, *Draw No Bet*, *Direct Win*).
* ⚡ **AI Staking Insights & Form Trends**: Instant odds rating, safe staking options, and recent form indicators (W/D/L) for every fixture.
* 🔍 **Live Search & Filter**: Search by team name or filter by date (*Today*, *Yesterday*, *Tomorrow*) and match status (*Live*, *Final*, *Upcoming*).

---

## 📡 Live Data Sources & Architecture

The system uses a smart **dual-stream architecture** so the mobile app stays lightning fast while the web dashboard accumulates historical records:

```
                            ┌─────────────────────────────────┐
                            │  GitHub Actions Scraper (.mjs)  │
                            └────────────────┬────────────────┘
                                             │
                     ┌───────────────────────┴───────────────────────┐
                     ▼                                               ▼
       ┌───────────────────────────┐                   ┌───────────────────────────┐
       │     FLUTTER APP STREAM    │                   │   WEB DASHBOARD STREAM    │
       │   (Rolling 7-Day Window)  │                   │  (Permanent History ++)   │
       ├───────────────────────────┤                   ├───────────────────────────┤
       │ • Endpoint: KV matchesData│                   │ • Endpoint: KV + Git JSON │
       │ • Yesterday + Today + 6d  │                   │ • docs/data/history.json  │
       │ • ~350 matches max        │                   │ • All past weeks & months │
       │ • Ultra fast on mobile    │                   │ • Lifetime win-rate stats │
       └───────────────────────────┘                   └───────────────────────────┘
```

### 1. Live Edge API Endpoint (Cloudflare Worker)
* **URL**: `https://ai-football-bot.xantechs00.workers.dev`
* **Response format**: JSON
* **CORS**: Enabled (`*`)
* **Contents**:
  * `matchesData.matches`: Current rolling 7-day fixtures for the Flutter app.
  * `historicalMatches`: Accumulated permanent history of completed matches.

### 2. Static Git Archive (GitHub Pages)
* **File path**: `docs/data/history.json`
* **URL**: `https://kwesiwindsurf-crypto.github.io/ai-football-predictions/data/history.json`
* **Purpose**: Auto-commits completed matches after full time so match history grows permanently on GitHub as days progress (`days ++`).

---

## ⚙️ How to Turn On the Website on GitHub (1-Time Setup)

1. Push this repository to GitHub:
   ```bash
   git add .
   git commit -m "feat: complete website dashboard, UCL support, and history archive"
   git push origin main
   ```
2. In your GitHub repository:
   * Go to **Settings** (top tab) ➔ **Pages** (in the left sidebar).
   * Under **Build and deployment**:
     * **Source**: `Deploy from a branch`
     * **Branch**: `main`
     * **Folder**: `/docs`
   * Click **Save**.
3. Within 1–2 minutes, your website will be live at:
   **`https://kwesiwindsurf-crypto.github.io/ai-football-predictions/`**

---

## 🤖 GitHub Actions Workflow

* Runs automatically on schedule (`.github/workflows/scrape.yml`):
  * **Every 20 mins** during match hours (`10:00 - 23:00 UTC`).
  * **Hourly** overnight (`00:00 - 09:00 UTC`).
  * **On every `git push`** to the `bot/` directory.
* Automatically fetches fixtures, calculates predictions, syncs Cloudflare KV, and archives completed games to `docs/data/history.json`.

---

## 💰 Monetization (Android)

The app has a **free tier with AdMob ads** and an optional **AI Scorecast PRO** Google Play subscription (weekly, monthly, yearly). Pro removes all ads, unlocks unlimited deep AI insights, and unlocks premium filters (Value picks, 70/80% confidence tiers, EV badges). Free users get 5 deep AI insight views per day and can watch a rewarded video ad for one extra view.

### 1. Google Play Console

Create three **subscriptions** (not one-time products) with these IDs (or your own — see the build flags below):

| Default product ID | Suggested name |
| --- | --- |
| `ai_scorecast_pro_weekly` | Weekly Pro |
| `ai_scorecast_pro_monthly` | Monthly Pro |
| `ai_scorecast_pro_yearly` | Yearly Pro |

Activate them and add at least one base plan + price for each country. The paywall reads titles/prices from Play at runtime.

### 2. AdMob

Create an AdMob app for `com.xantechs.predictions`, then create one **Banner**, one **Interstitial** (video), and one **Rewarded** ad unit. Link the AdMob app to Firebase/Google Play if you use mediation.

Your live IDs are bundled for release/profile builds:

| Slot | Ad unit ID |
| --- | --- |
| Banner (nav bar) | `ca-app-pub-4148651982913885/8209932895` |
| Interstitial (AI insights) | `ca-app-pub-4148651982913885/3149177909` |
| Rewarded (AI insights) | `ca-app-pub-4148651982913885/6828568468` |
| App ID | `ca-app-pub-4148651982913885~1711973153` |

**Debug builds always use Google's test app ID and platform-specific test unit IDs**, so local development never burns real impressions. Run `flutter run` with no AdMob flags for testing. The app ID is declared natively (Android manifest placeholder + iOS `Info.plist`/xcconfig); unit IDs live in Dart. See [docs/admob.md](docs/admob.md) for placements, test IDs, and the policy review.

### 3. Production build command

```bash
flutter build apk --release \
  --dart-define=PRO_WEEKLY_ID=ai_scorecast_pro_weekly \
  --dart-define=PRO_MONTHLY_ID=ai_scorecast_pro_monthly \
  --dart-define=PRO_YEARLY_ID=ai_scorecast_pro_yearly \
  --dart-define=ADMOB_BANNER_ID=ca-app-pub-4148651982913885/8209932895 \
  --dart-define=ADMOB_INTERSTRIAL_ID=ca-app-pub-4148651982913885/3149177909 \
  --dart-define=ADMOB_REWARDED_ID=ca-app-pub-4148651982913885/6828568468 \
  --dart-define=ADMOB_TEST_DEVICE_IDS=YOUR_TEST_DEVICE_ID \
  -PadmobAppId=ca-app-pub-4148651982913885~1711973153
```

`--dart-define=ADS_ENABLED=false` disables all ad loading (useful for testing the Pro experience). The AdMob **app ID** is injected into `AndroidManifest.xml` via the Gradle property `-PadmobAppId=...`; the **unit IDs** are Dart defines. Debug forces Google's test IDs regardless of these flags.

### 4. Notes

* Entitlement is cached in local storage and refreshed from Google Play on every app start with `restorePurchases()`. There is still no user account system.
* Purchase verification is client-side only. For stricter protection, add Play's server-side purchase verification / Real-time Developer Notifications before scaling.
* Add your AdMob privacy & consent messaging (UMP) if you serve ads in EEA/UK markets; the current integration does not show a consent form.
* `docs/privacy.html` has been updated to disclose ads and subscriptions. Publish that page before release.

