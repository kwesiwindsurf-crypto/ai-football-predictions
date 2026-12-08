import http from 'http';
import fs from 'fs';
import path from 'path';
import crypto from 'crypto';
import zlib from 'zlib';
import { fileURLToPath } from 'url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));

// ─── Environment & Config ────────────────────────────────────────────────────
const PORT = process.env.PORT || 3000;
const CLOUDFLARE_SEED_URL = process.env.CLOUDFLARE_SEED_URL || 'https://ai-football-bot.xantechs00.workers.dev';
const POLL_INTERVAL_MS = 30 * 1000; // Poll ESPN every 30 seconds in memory (0 quota!)
// A record still flagged live this long after kickoff, and absent from ESPN's board, is over.
const MAX_LIVE_DURATION_MS = 3 * 60 * 60 * 1000;

// Background FCM goal push alerts are opt-in only so closed/backgrounded devices
// are not alerted remotely; the app handles live goal alerts in-app when active.
const ENABLE_BACKGROUND_GOAL_PUSH = process.env.ENABLE_BACKGROUND_GOAL_PUSH === 'true';

// Load Firebase Service Account if available (only used when ENABLE_BACKGROUND_GOAL_PUSH=true)
let serviceAccount = null;
const saPath = path.join(__dirname, 'service_account.json');
if (!ENABLE_BACKGROUND_GOAL_PUSH) {
  console.log('🔕 Background FCM goal pushes disabled (alerts handled in-app while live).');
} else if (process.env.FIREBASE_SERVICE_ACCOUNT) {
  try {
    serviceAccount = JSON.parse(process.env.FIREBASE_SERVICE_ACCOUNT);
    console.log(`✅ Loaded Firebase service account from env (project: ${serviceAccount.project_id})`);
  } catch (e) {
    console.warn('⚠️ Could not parse FIREBASE_SERVICE_ACCOUNT env:', e.message);
  }
} else if (fs.existsSync(saPath)) {
  try {
    serviceAccount = JSON.parse(fs.readFileSync(saPath, 'utf8'));
    console.log('✅ Loaded Firebase service account from service_account.json');
  } catch (e) {
    console.warn('⚠️ Could not read local service_account.json:', e.message);
  }
} else {
  console.log('🔕 No Firebase credential found — goal push alerts are disabled.');
}

// ─── Watched ESPN League Slugs ────────────────────────────────────────────────
// The 'all' slug catches worldwide matches; top leagues are queried for rich details
const ESPN_WATCHED_LEAGUES = [
  'all',
  'eng.1', 'eng.league_cup', 'eng.fa', 'esp.1', 'ita.1', 'ger.1', 'fra.1',
  'uefa.champions', 'uefa.europa', 'uefa.europa.conf',
  'ned.1', 'por.1', 'tur.1', 'bel.1', 'sco.1',
  'mex.1', 'usa.1', 'bra.1', 'arg.1', 'sau.1'
];

// ─── In-Memory State (Lives in RAM — ZERO Write Quotas) ────────────────────────
let soccerData = {
  matchesData: {
    lastUpdated: new Date().toISOString(),
    scrapedBy: 'render-live-node',
    hasLiveGame: false,
    matches: []
  },
  standingsData: {
    lastUpdated: new Date().toISOString(),
    standingsByLeague: []
  }
};

let previousScoresMap = new Map(); // id -> { homeScore, awayScore }
let isPolling = false;
let lastPollAttemptMs = 0;
let lastKvSyncMs = Date.now();
const KV_RESEED_INTERVAL_MS = 30 * 60 * 1000; // Check Cloudflare KV every 30m for newly scraped fixtures

const FT_MEMORY_GRACE_MS = 12 * 60 * 60 * 1000; // Keep FT in RAM 12h so new users always catch FT, then evict

// Keep only live games (including yesterday's spillover) and upcoming matches
// kicking off soon (-4h..+6h). Already-FT/postponed/cancelled games stay on
// Cloudflare KV and are excluded from Render's live RAM.
function filterLiveWindowMatches(matches, nowMs = Date.now()) {
  if (!Array.isArray(matches)) return [];
  const minMs = nowMs - 4 * 60 * 60 * 1000;
  const maxMs = nowMs + 6 * 60 * 60 * 1000;
  return matches.filter(m => {
    if (!m) return false;
    if (m.status === 'live') return true;
    if (m.status === 'finished' || m.statusShort === 'FT' ||
      m.status === 'postponed' || m.status === 'cancelled') {
      return false;
    }
    const ms = m.date ? Date.parse(m.date) : NaN;
    if (Number.isNaN(ms)) return false;
    return ms >= minMs && ms <= maxMs;
  });
}

// ─── Safe Network Fetch Helper ────────────────────────────────────────────────
async function safeFetchJson(url, timeoutMs = 25000) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const res = await fetch(url, {
      signal: controller.signal,
      headers: {
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
        'Accept': 'application/json, text/plain, */*',
        'Accept-Language': 'en-US,en;q=0.9'
      }
    });
    if (!res.ok) return null;
    return await res.json();
  } catch (_) {
    return null;
  } finally {
    clearTimeout(timer);
  }
}

// ─── Seed Initial State from Cloudflare / Local History on Startup ────────────
async function seedInitialData(retries = 3) {
  console.log('🔄 Seeding initial predictions and matches data from Cloudflare KV...');
  for (let attempt = 1; attempt <= retries; attempt++) {
    try {
      const data = await safeFetchJson(CLOUDFLARE_SEED_URL, 12000);
      if (data && data.matchesData && Array.isArray(data.matchesData.matches) && data.matchesData.matches.length > 0) {
        const total = data.matchesData.matches.length;
        data.matchesData.matches = filterLiveWindowMatches(data.matchesData.matches);
        soccerData = data;
        console.log(`✅ Seeded ${soccerData.matchesData.matches.length}/${total} active-window matches from Cloudflare KV (attempt ${attempt}).`);
        initScoresMap();
        return true;
      }
    } catch (err) {
      console.warn(`Seed attempt ${attempt} failed:`, err.message);
    }
    if (attempt < retries) {
      await new Promise(r => setTimeout(r, 2000));
    }
  }

  // Fallback to local history.json if available
  try {
    const historyPath = path.join(__dirname, '..', 'docs', 'data', 'history.json');
    if (fs.existsSync(historyPath)) {
      const history = JSON.parse(fs.readFileSync(historyPath, 'utf8'));
      if (Array.isArray(history)) {
        soccerData.matchesData.matches = history.slice(0, 50);
        console.log(`✅ Seeded ${soccerData.matchesData.matches.length} matches from local history.`);
        initScoresMap();
        return true;
      }
    }
  } catch (err) {
    console.warn('Could not seed from history.json:', err.message);
  }
  return false;
}

function initScoresMap() {
  previousScoresMap.clear();
  for (const m of (soccerData.matchesData.matches || [])) {
    if (m.id) {
      previousScoresMap.set(String(m.id), {
        homeScore: m.homeScore || 0,
        awayScore: m.awayScore || 0
      });
    }
  }
}

async function syncNewFixturesFromKv(nowMs = Date.now()) {
  try {
    const data = await safeFetchJson(CLOUDFLARE_SEED_URL, 12000);
    const incoming = data?.matchesData?.matches;
    if (!Array.isArray(incoming) || incoming.length === 0) return;

    const current = soccerData.matchesData?.matches || [];
    const existingIds = new Set(current.map(m => String(m.id)));
    const fresh = filterLiveWindowMatches(incoming, nowMs).filter(m => !existingIds.has(String(m.id)));
    if (fresh.length > 0) {
      soccerData.matchesData.matches = [...current, ...fresh];
      for (const m of fresh) {
        if (m.id) previousScoresMap.set(String(m.id), { homeScore: m.homeScore || 0, awayScore: m.awayScore || 0 });
      }
      console.log(`🔄 Merged ${fresh.length} new fixture(s) from Cloudflare KV into Render RAM.`);
    }
  } catch (_) {}
}

// ─── Live Poller Engine (Runs in RAM every 45s when active, 5m when idle) ─────
async function pollLiveScores() {
  if (isPolling) return;
  isPolling = true;

  try {
    // If RAM is empty (e.g. server restarted or spun up), seed from Cloudflare KV immediately
    if (!soccerData.matchesData?.matches || soccerData.matchesData.matches.length === 0) {
      console.log('⚠️ RAM empty before poll, seeding from Cloudflare KV...');
      await seedInitialData(2);
      lastKvSyncMs = Date.now();
    } else if (Date.now() - lastKvSyncMs >= KV_RESEED_INTERVAL_MS) {
      lastKvSyncMs = Date.now();
      await syncNewFixturesFromKv(lastKvSyncMs);
    }

    const now = new Date();
    const nowMs = now.getTime();
    const activeWindow = soccerData.matchesData?.matches || [];
    const hasActiveOrSoon = activeWindow.some(m => {
      if (m.status === 'live') return true;
      if (m.status === 'notStarted' && m.date) {
        const ms = Date.parse(m.date);
        return !Number.isNaN(ms) && ms <= nowMs + 15 * 60 * 1000 && ms >= nowMs - 4 * 60 * 60 * 1000;
      }
      return false;
    });
    // Quiet-hours throttle: only poll every 5 min when nothing is live or <15m to kickoff
    if (!hasActiveOrSoon && nowMs - lastPollAttemptMs < 5 * 60 * 1000) {
      return;
    }
    lastPollAttemptMs = nowMs;

    // No `dates=` param: ESPN picks the board from its own day boundary (US Eastern).
    // Pinning dates=<UTC day> hid every match that kicks off after 00:00 UTC, which froze
    // the entire Americas evening slate mid-match from midnight until roughly 05:00 UTC.
    const requests = ESPN_WATCHED_LEAGUES.map(async (slug) => {
      const query = slug === 'all' ? '?limit=300' : '';
      const url = `https://site.api.espn.com/apis/site/v2/sports/soccer/${slug}/scoreboard${query}`;
      const json = await safeFetchJson(url);
      return json?.events || [];
    });

    const results = await Promise.all(requests);
    const allEvents = results.flat();

    if (allEvents.length === 0) {
      console.warn('⚠️ ESPN returned 0 events across watched leagues (running stale-live check only).');
    }

    let hasLiveGame = false;
    let staleLiveDemoted = 0;
    const liveSnapshot = new Map();
    const liveByTeams = new Map();

    for (const evt of allEvents) {
      const comp = evt.competitions?.[0];
      if (!comp) continue;

      const home = comp.competitors?.find(c => c.homeAway === 'home');
      const away = comp.competitors?.find(c => c.homeAway === 'away');
      const state = comp.status?.type?.state; // 'pre', 'in', 'post'
      const statusName = (comp.status?.type?.name || '').toUpperCase();
      const detail = comp.status?.type?.detail || comp.status?.type?.description || '';
      const shortDetail = comp.status?.type?.shortDetail || detail;
      const clock = comp.status?.displayClock || '';

      const isPostponed = statusName.includes('POSTPONED') ||
        statusName.includes('CANCEL') ||
        statusName.includes('SUSPEND') ||
        statusName.includes('DELAY') ||
        statusName.includes('ABANDON') ||
        /postp|ppd|canc|susp/i.test(shortDetail) ||
        /postponed|cancel|suspend/i.test(detail);

      // Render owns live telemetry only. Skipping `pre` events means upcoming
      // matches are left completely untouched — their scraped odds and locked
      // predictions can never be overwritten by the 30s poller.
      if (state === 'pre' && !isPostponed) continue;

      if (state === 'in' && !isPostponed) {
        hasLiveGame = true;
      }

      const homeTeam = home?.team?.displayName || home?.team?.name || 'Home';
      const awayTeam = away?.team?.displayName || away?.team?.name || 'Away';
      const homeScore = parseInt(home?.score || '0', 10);
      const awayScore = parseInt(away?.score || '0', 10);
      const slugKey = `${homeTeam}-${awayTeam}`.replace(/\s+/g, '-').toLowerCase();
      const normKey = `${homeTeam.toLowerCase().replace(/[^a-z0-9]/g, '')}-${awayTeam.toLowerCase().replace(/[^a-z0-9]/g, '')}`;

      // ─── Extract Team Telemetry Statistics Helper ──────────────────────────────
      function extractTeamStats(statistics) {
        if (!Array.isArray(statistics)) return {};
        const map = {};
        for (const s of statistics) {
          if (s.name && s.displayValue !== undefined) {
            map[s.name] = s.displayValue;
          }
        }
        return {
          possession: parseFloat(map.possessionPct || '0') || 0,
          shots: parseInt(map.totalShots || '0', 10) || 0,
          shotsOnTarget: parseInt(map.shotsOnTarget || '0', 10) || 0,
          corners: parseInt(map.wonCorners || '0', 10) || 0,
          fouls: parseInt(map.foulsCommitted || '0', 10) || 0,
          yellowCards: parseInt(map.yellowCards || '0', 10) || 0,
          redCards: parseInt(map.redCards || '0', 10) || 0,
          saves: parseInt(map.saves || '0', 10) || 0,
          offsides: parseInt(map.offsides || '0', 10) || 0,
          accuratePasses: parseInt(map.accuratePasses || '0', 10) || 0,
          totalPasses: parseInt(map.totalPasses || '0', 10) || 0,
          passAccuracy: parseFloat(map.passPct || '0') ? Math.round(parseFloat(map.passPct) * (parseFloat(map.passPct) <= 1 ? 100 : 1)) : 0,
          tackles: parseInt(map.effectiveTackles || map.totalTackles || '0', 10) || 0,
          interceptions: parseInt(map.interceptions || '0', 10) || 0,
        };
      }

      function extractTeamLogo(compObj) {
        if (!compObj || !compObj.team) return '';
        const t = compObj.team;
        if (t.logo && typeof t.logo === 'string' && t.logo.startsWith('http')) return t.logo;
        if (Array.isArray(t.logos) && t.logos.length > 0) {
          const href = t.logos[0]?.href;
          if (href && typeof href === 'string' && href.startsWith('http')) return href;
        }
        if (t.id) {
          return `https://a.espncdn.com/i/teamlogos/soccer/500/${t.id}.png`;
        }
        return '';
      }

      const homeId = String(home?.id || '');
      const details = comp.details || [];
      const events = details.map(d => {
        const isHome = String(d.team?.id || '') === homeId;
        const athlete1 = d.athletesInvolved?.[0] || {};
        const athlete2 = d.athletesInvolved?.[1] || {};
        const isSub = d.type?.text?.toLowerCase().includes('substitution') || d.type?.id === '11';
        const playerIn = athlete1.displayName || athlete1.shortName || '';
        const playerOut = athlete2.displayName || athlete2.shortName || '';
        const playerName = isSub
          ? (playerIn ? `▲ ${playerIn}${playerOut ? ' (for ▼ ' + playerOut + ')' : ''}` : 'Substitution')
          : (athlete1.displayName || athlete1.shortName || 'Unknown');
        const typeText = d.type?.text || (d.scoringPlay ? 'Goal' : (d.redCard ? 'Red Card' : (d.yellowCard ? 'Yellow Card' : 'Event')));

        return {
          type: typeText,
          clock: d.clock?.displayValue || '',
          team: isHome ? 'home' : 'away',
          player: playerName,
          playerIn: playerIn || null,
          playerOut: playerOut || null,
          scoringPlay: !!d.scoringPlay,
          redCard: !!d.redCard || typeText.toLowerCase().includes('red card'),
          yellowCard: !!d.yellowCard || typeText.toLowerCase().includes('yellow card'),
          penalty: !!d.penaltyKick,
          ownGoal: !!d.ownGoal
        };
      });

      const homeScorers = events
        .filter(ev => ev.team === 'home' && ev.scoringPlay)
        .map(ev => `${ev.player} ${ev.clock}${ev.penalty ? ' (P)' : ''}${ev.ownGoal ? ' (OG)' : ''}`);

      const awayScorers = events
        .filter(ev => ev.team === 'away' && ev.scoringPlay)
        .map(ev => `${ev.player} ${ev.clock}${ev.penalty ? ' (P)' : ''}${ev.ownGoal ? ' (OG)' : ''}`);

      const hStats = extractTeamStats(home?.statistics);
      const aStats = extractTeamStats(away?.statistics);
      const hasStats = (hStats.shots > 0 || aStats.shots > 0 || hStats.possession > 0 || hStats.corners > 0);

      const stats = hasStats ? {
        possessionHome: hStats.possession || (aStats.possession ? Math.round((100 - aStats.possession) * 10) / 10 : 50),
        possessionAway: aStats.possession || (hStats.possession ? Math.round((100 - hStats.possession) * 10) / 10 : 50),
        shotsHome: hStats.shots,
        shotsAway: aStats.shots,
        shotsOnTargetHome: hStats.shotsOnTarget,
        shotsOnTargetAway: aStats.shotsOnTarget,
        cornersHome: hStats.corners,
        cornersAway: aStats.corners,
        foulsHome: hStats.fouls,
        foulsAway: aStats.fouls,
        yellowCardsHome: hStats.yellowCards,
        yellowCardsAway: aStats.yellowCards,
        redCardsHome: hStats.redCards,
        redCardsAway: aStats.redCards,
        savesHome: hStats.saves,
        savesAway: aStats.saves,
        offsidesHome: hStats.offsides,
        offsidesAway: aStats.offsides,
        accuratePassesHome: hStats.accuratePasses,
        accuratePassesAway: aStats.accuratePasses,
        totalPassesHome: hStats.totalPasses,
        totalPassesAway: aStats.totalPasses,
        passAccuracyHome: hStats.passAccuracy,
        passAccuracyAway: aStats.passAccuracy,
        tacklesHome: hStats.tackles,
        tacklesAway: aStats.tackles,
        interceptionsHome: hStats.interceptions,
        interceptionsAway: aStats.interceptions
      } : null;

      const venueName = comp.venue?.fullName || '';
      const venueCity = comp.venue?.address?.city || '';
      const venue = venueName ? `${venueName}${venueCity ? ', ' + venueCity : ''}` : null;
      const attendance = comp.attendance || null;
      const seriesSummary = comp.series?.summary || (comp.series?.description ? `${comp.series.title || 'Aggregate'}: ${comp.series.description}` : null);
      const referee = (comp.officials && comp.officials[0]?.displayName) || null;

      const matchData = {
        id: evt.id,
        name: evt.name,
        date: evt.date || null,
        state: state,
        isPostponed: isPostponed,
        clock: clock,
        detail: detail,
        shortDetail: shortDetail,
        homeTeam: homeTeam,
        awayTeam: awayTeam,
        homeScore: homeScore,
        awayScore: awayScore,
        events: events,
        homeScorers: homeScorers,
        awayScorers: awayScorers,
        stats: stats,
        homeLogo: extractTeamLogo(home),
        awayLogo: extractTeamLogo(away),
        venue: venue,
        venueName: venueName || null,
        venueCity: venueCity || null,
        attendance: attendance,
        seriesSummary: seriesSummary,
        referee: referee,
      };

      const dateKey = (evt.date || '').slice(0, 10);
      liveSnapshot.set(String(evt.id), matchData);
      if (dateKey) liveSnapshot.set(`${slugKey}-${dateKey}`, matchData);
      if (normKey.length > 1) {
        if (!liveByTeams.has(normKey)) liveByTeams.set(normKey, []);
        liveByTeams.get(normKey).push(matchData);
      }
    }

    // ── Detect Goals & Send FCM Push Alerts ──
    const goalAlerts = [];
    for (const [id, match] of liveSnapshot.entries()) {
      if (!/^\d+$/.test(id)) continue; // Only process numeric IDs once

      const prev = previousScoresMap.get(id);
      if (prev && match.state === 'in') {
        if (match.homeScore > prev.homeScore) {
          const latestGoal = (match.events || []).filter(e => e.team === 'home' && e.scoringPlay).slice(-1)[0];
          const scorerName = latestGoal ? latestGoal.player : match.homeTeam;
          goalAlerts.push({
            title: `⚽ GOAL! ${scorerName} (${match.homeTeam})`,
            body: `${scorerName} scored! (${match.clock || match.shortDetail})\n${match.homeTeam} ${match.homeScore} - ${match.awayScore} ${match.awayTeam}`,
            matchId: id,
          });
        } else if (match.awayScore > prev.awayScore) {
          const latestGoal = (match.events || []).filter(e => e.team === 'away' && e.scoringPlay).slice(-1)[0];
          const scorerName = latestGoal ? latestGoal.player : match.awayTeam;
          goalAlerts.push({
            title: `⚽ GOAL! ${scorerName} (${match.awayTeam})`,
            body: `${scorerName} scored! (${match.clock || match.shortDetail})\n${match.homeTeam} ${match.homeScore} - ${match.awayScore} ${match.awayTeam}`,
            matchId: id,
          });
        }
      }

      // Update scores in memory map
      previousScoresMap.set(id, {
        homeScore: match.homeScore,
        awayScore: match.awayScore
      });
    }

    if (ENABLE_BACKGROUND_GOAL_PUSH && goalAlerts.length > 0 && serviceAccount) {
      broadcastGoalAlerts(goalAlerts, serviceAccount).catch(err =>
        console.error('Push notification error:', err.message)
      );
    }

    // ── Update In-Memory Match Records for Flutter ──
    const existingMatches = soccerData.matchesData?.matches || [];
    for (const m of existingMatches) {
      if (m._ftAt) continue; // Already FT/postponed — skip all matching/polling work
      const slugKey = `${m.homeTeam}-${m.awayTeam}`.replace(/\s+/g, '-').toLowerCase();
      const normKey = `${(m.homeTeam || '').toLowerCase().replace(/[^a-z0-9]/g, '')}-${(m.awayTeam || '').toLowerCase().replace(/[^a-z0-9]/g, '')}`;
      const mDateKey = (m.date || '').slice(0, 10);
      const mDateMs = m.date ? Date.parse(m.date) : NaN;
      const live = (m.espnEventId && liveSnapshot.get(String(m.espnEventId))) ||
        liveSnapshot.get(String(m.id)) ||
        (mDateKey && liveSnapshot.get(`${slugKey}-${mDateKey}`)) ||
        (!Number.isNaN(mDateMs)
          ? (liveByTeams.get(normKey) || []).find(cand => {
            const cMs = cand.date ? Date.parse(cand.date) : NaN;
            return !Number.isNaN(cMs) && Math.abs(mDateMs - cMs) <= 18 * 3600 * 1000;
          })
          : null);

      if (live) {
        m.homeScore = live.homeScore;
        m.awayScore = live.awayScore;
        m.events = live.events || [];
        m.homeScorers = live.homeScorers || [];
        m.awayScorers = live.awayScorers || [];
        if (live.stats) m.stats = live.stats;
        if (live.homeLogo && (!m.homeLogo || !m.homeLogo.startsWith('http'))) m.homeLogo = live.homeLogo;
        if (live.awayLogo && (!m.awayLogo || !m.awayLogo.startsWith('http'))) m.awayLogo = live.awayLogo;
        if (live.venue) m.venue = live.venue;
        if (live.attendance) m.attendance = live.attendance;
        if (live.seriesSummary) m.seriesSummary = live.seriesSummary;
        if (live.referee) m.referee = live.referee;

        if (live.isPostponed) {
          m.status = 'postponed';
          m.statusShort = 'PT';
          m.homeScore = null;
          m.awayScore = null;
        } else if (live.state === 'in') {
          m.status = 'live';
          m.statusShort = live.shortDetail || live.detail || live.clock || 'LIVE';
          const parsedMin = parseInt(live.clock || live.detail || '0', 10);
          if (!isNaN(parsedMin) && parsedMin > 0) {
            m.elapsed = parsedMin;
          }
        } else if (live.state === 'post') {
          m.status = 'finished';
          m.statusShort = 'FT';
        }
      } else if (m.status === 'live') {
        // Still flagged live but no longer on the board: close it out rather than
        // letting a finished match wear a frozen LIVE badge until the next daily scrape.
        const kickoff = new Date(m.date).getTime();
        if (!isNaN(kickoff) && now.getTime() - kickoff > MAX_LIVE_DURATION_MS) {
          m.status = 'finished';
          m.statusShort = 'FT';
          m.elapsed = null;
          staleLiveDemoted++;
        }
      }

      if (m.status === 'finished' || m.statusShort === 'FT' ||
        m.status === 'postponed' || m.status === 'cancelled') {
        if (!m._ftAt) m._ftAt = nowMs;
      }
    }

    // Evict FT/postponed matches from RAM once the 15m grace window expires
    const beforeCount = existingMatches.length;
    soccerData.matchesData.matches = existingMatches.filter(m => {
      if (!m._ftAt) return true;
      const keep = (nowMs - m._ftAt) < FT_MEMORY_GRACE_MS;
      if (!keep && m.id) previousScoresMap.delete(String(m.id));
      return keep;
    });
    const evictedFt = beforeCount - soccerData.matchesData.matches.length;
    if (evictedFt > 0) {
      console.log(`🗑️ Evicted ${evictedFt} finished match(es) from Render RAM (active in RAM: ${soccerData.matchesData.matches.length}).`);
    }

    if (staleLiveDemoted > 0) {
      console.log(`🧹 Demoted ${staleLiveDemoted} stale LIVE record(s) no longer reported in play.`);
    }

    soccerData.matchesData.lastUpdated = now.toISOString();
    soccerData.matchesData.hasLiveGame = hasLiveGame;

  } catch (err) {
    console.error('❌ Poller error (silently recovered):', err.message);
  } finally {
    isPolling = false;
  }
}

// ─── Firebase HTTP v1 Modern Push Sender ─────────────────────────────────────
let cachedAccessToken = null;
let tokenExpiresAt = 0;

async function getGoogleOAuth2Token(sa) {
  const nowSec = Math.floor(Date.now() / 1000);
  if (cachedAccessToken && nowSec < tokenExpiresAt - 60) {
    return cachedAccessToken;
  }

  const iat = nowSec;
  const exp = iat + 3600;

  const header = { alg: 'RS256', typ: 'JWT' };
  const payload = {
    iss: sa.client_email,
    sub: sa.client_email,
    aud: 'https://oauth2.googleapis.com/token',
    iat,
    exp,
    scope: 'https://www.googleapis.com/auth/firebase.messaging',
  };

  const b64Url = (str) => Buffer.from(str).toString('base64url');
  const unsignedToken = `${b64Url(JSON.stringify(header))}.${b64Url(JSON.stringify(payload))}`;

  const signer = crypto.createSign('RSA-SHA256');
  signer.update(unsignedToken);
  signer.end();
  const signature = signer.sign(sa.private_key, 'base64url');
  const signedJwt = `${unsignedToken}.${signature}`;

  const res = await fetch('https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      assertion: signedJwt,
    }),
  });

  if (!res.ok) {
    console.error('OAuth token exchange failed:', await res.text());
    return null;
  }

  const json = await res.json();
  cachedAccessToken = json.access_token;
  tokenExpiresAt = nowSec + (json.expires_in || 3600);
  return cachedAccessToken;
}

async function broadcastGoalAlerts(alerts, sa) {
  try {
    const token = await getGoogleOAuth2Token(sa);
    if (!token) return;

    const projectId = sa.project_id || 'ai-football-predictions-a6ff9';
    const fcmEndpoint = `https://fcm.googleapis.com/v1/projects/${projectId}/messages:send`;

    for (const alert of alerts) {
      console.log(`📢 Sending FCM Push Alert: ${alert.title}`);
      const pushRes = await fetch(fcmEndpoint, {
        method: 'POST',
        headers: {
          'Authorization': `Bearer ${token}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          message: {
            topic: 'live_scores',
            notification: {
              title: alert.title,
              body: alert.body,
            },
            data: {
              matchId: String(alert.matchId),
              click_action: 'FLUTTER_NOTIFICATION_CLICK',
            },
            android: {
              priority: 'high',
              notification: {
                sound: 'default',
                channel_id: 'live_scores_channel',
              },
            },
          },
        }),
      });
      // A rejected send used to be indistinguishable from a delivered one.
      if (pushRes.ok) {
        console.log(`✅ FCM accepted the alert for match ${alert.matchId}`);
      } else {
        console.error(`❌ FCM rejected the alert: HTTP ${pushRes.status} ${(await pushRes.text()).slice(0, 300)}`);
      }
    }
  } catch (err) {
    console.error('Failed to send goal alerts via Firebase v1:', err.message);
  }
}

// ─── HTTP Web Server (Serves Flutter App & UptimeRobot Ping) ─────────────────
const server = http.createServer(async (req, res) => {
  const headers = {
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Methods': 'GET, POST, OPTIONS, HEAD',
    'Access-Control-Allow-Headers': '*',
    'Content-Type': 'application/json'
  };

  if (req.method === 'OPTIONS') {
    res.writeHead(204, headers);
    return res.end();
  }

  const url = new URL(req.url, `http://${req.headers.host || 'localhost'}`);

  const userAgent = (req.headers['user-agent'] || '').toLowerCase();

  // 1. Keep-Alive / Health Endpoint for cron-job.org & Uptime monitors (Keeps Render awake 24/7)
  if (
    url.pathname === '/health' ||
    url.pathname === '/ping' ||
    userAgent.includes('cron-job.org') ||
    userAgent.includes('uptimerobot') ||
    userAgent.includes('better uptime')
  ) {
    res.writeHead(200, { ...headers, 'Content-Type': 'text/plain' });
    return res.end('OK');
  }

  // 2. Manual Refresh Trigger
  if (url.pathname === '/refresh') {
    pollLiveScores();
    res.writeHead(200, headers);
    return res.end(JSON.stringify({ status: 'ok', message: 'Live refresh triggered' }));
  }

  // 3. Receive Webhook or Scraper Push (to update base predictions and standings)
  if (req.method === 'POST' && url.pathname === '/api/update') {
    let body = '';
    req.on('data', chunk => { body += chunk; });
    req.on('end', () => {
      try {
        const payload = JSON.parse(body);
        if (payload.matchesData) {
          if (Array.isArray(payload.matchesData.matches)) {
            payload.matchesData.matches = filterLiveWindowMatches(payload.matchesData.matches);
          }
          soccerData = payload;
          initScoresMap();
          res.writeHead(200, headers);
          return res.end(JSON.stringify({ success: true, count: payload.matchesData?.matches?.length }));
        }
      } catch (e) {
        res.writeHead(400, headers);
        return res.end(JSON.stringify({ error: e.message }));
      }
    });
    return;
  }

  // 4. Lightweight Live Scores Endpoint (/live or ?live=1)
  // Returns live matches and matches finished today with live telemetry (< 20 KB)
  if (url.pathname === '/live' || url.searchParams.get('live') === '1') {
    const todayStr = new Date().toISOString().slice(0, 10);
    const now = Date.now();
    const liveMatches = (soccerData.matchesData?.matches || []).filter(m => {
      // 1. All currently active matches
      if (m.status === 'live') return true;

      // 2. Any match finished today (FT) or within the last 24 hours
      if (m.status === 'finished' || m.statusShort === 'FT') {
        if (m.date && m.date.startsWith(todayStr)) return true;
        const matchTime = new Date(m.date).getTime();
        if (!isNaN(matchTime) && (now - matchTime) > 0 && (now - matchTime) < 24 * 60 * 60 * 1000) {
          return true;
        }
      }

      // 3. Any match scheduled today that changed state from notStarted (postponed, etc.)
      if (m.status && m.status !== 'notStarted' && m.date && m.date.startsWith(todayStr)) {
        return true;
      }

      return false;
    }).map(m => ({
      id: m.id,
      homeTeam: m.homeTeam,
      awayTeam: m.awayTeam,
      homeLogo: m.homeLogo,
      awayLogo: m.awayLogo,
      league: m.league,
      date: m.date,
      status: m.status,
      statusShort: m.statusShort,
      homeScore: m.homeScore,
      awayScore: m.awayScore,
      elapsed: m.elapsed,
      events: m.events || [],
      homeScorers: m.homeScorers || [],
      awayScorers: m.awayScorers || [],
      stats: m.stats || null,
      referee: m.referee || null,
      venue: m.venue || null,
      attendance: m.attendance || null,
      seriesSummary: m.seriesSummary || null,
    }));
    const livePayload = {
      status: 'ok',
      lastUpdated: soccerData.matchesData?.lastUpdated || new Date().toISOString(),
      hasLiveGame: soccerData.matchesData?.hasLiveGame ?? false,
      count: liveMatches.length,
      matches: liveMatches
    };
    res.writeHead(200, {
      ...headers,
      'Cache-Control': 'public, max-age=5, s-maxage=5, stale-while-revalidate=2'
    });
    return res.end(JSON.stringify(livePayload));
  }

  // 5. Default: Return full soccer dataset to Flutter (with GZIP compression support)
  const acceptEncoding = (req.headers['accept-encoding'] || '').toLowerCase();
  const jsonStr = JSON.stringify(soccerData);

  const defaultHeaders = {
    ...headers,
    'Cache-Control': 'public, max-age=60, s-maxage=60, stale-while-revalidate=30'
  };

  if (acceptEncoding.includes('gzip')) {
    zlib.gzip(jsonStr, (err, compressed) => {
      if (err) {
        res.writeHead(200, defaultHeaders);
        return res.end(jsonStr);
      }
      res.writeHead(200, {
        ...defaultHeaders,
        'Content-Encoding': 'gzip',
        'Content-Type': 'application/json'
      });
      res.end(compressed);
    });
    return;
  }

  res.writeHead(200, defaultHeaders);
  res.end(jsonStr);
});

// ─── Startup Sequence ────────────────────────────────────────────────────────
server.listen(PORT, async () => {
  console.log(`\n======================================================`);
  console.log(`🚀 24/7 Unlimited Live Score Server started on port ${PORT}`);
  console.log(`   Health Check: http://localhost:${PORT}/health`);
  console.log(`   Flutter API:  http://localhost:${PORT}/`);
  console.log(`======================================================\n`);

  // Seed data on boot
  await seedInitialData();

  // Run initial poll immediately
  await pollLiveScores();

  // Poll continuously every 30 seconds
  setInterval(pollLiveScores, POLL_INTERVAL_MS);
});
