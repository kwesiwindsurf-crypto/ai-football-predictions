import fs from 'fs';
import path from 'path';
import { fileURLToPath, pathToFileURL } from 'url';

// Nightly pipeline: scrape ESPN → build predictions → push to Render + Cloudflare KV
// → post the Telegram digest. Runs at 23:59 UTC from GitHub Actions (dispatched
// by the Cloudflare Worker cron). A prediction locks once its match kicks off.
const __dirname = path.dirname(fileURLToPath(import.meta.url));

const CF_ACCOUNT_ID = process.env.CF_ACCOUNT_ID;
const CF_API_TOKEN = process.env.CF_API_TOKEN;
const CF_KV_NS_ID = process.env.CF_KV_NAMESPACE_ID;
const TELEGRAM_BOT_TOKEN = process.env.TELEGRAM_BOT_TOKEN;
const TELEGRAM_CHAT_ID = process.env.TELEGRAM_CHAT_ID;
const KV_KEY = 'latest_soccer_data';

// ─── Keywords used to filter out women's / youth / irrelevant matches ─────────
const EXCLUDED_LEAGUE_KEYWORDS = [
  'women', 'woman', 'femenino', 'femenina', 'femenil', 'feminine', 'feminina',
  'femminile', 'féminine', 'feminin', 'frauen', 'dames', 'femmes', 'ladies',
  'nwsl', 'wsl', 'u17', 'u19', 'u20', 'u21', 'u23',
  'youth', 'reserve',
  'ncaa', 'college',
  // Women's competitions whose ESPN label carries no "women"/"fem" marker
  'usl super league', 'd1 arkema', 'arkema'
];

// Full-league patterns for women's competitions whose names would produce
// false positives with a plain substring check (e.g. "liga f" must not
// exclude Argentina's Torneo Federal A).
const EXCLUDED_LEAGUE_PATTERNS = [
  /\bliga\s+f\b/,              // Spain - Liga F (women)
  /\bpremi[eè]re\s+ligue\b/,   // France - Première Ligue (D1 Féminine)
  /\bwe\s+league\b/,           // Japan - WE League (women)
  /\bw\s+league\b/
];

// ─── ESPN league slugs to fetch fixtures for (covers major leagues + cups) ────
// Format: { slug, label }  — slug is used in ESPN API URL
const ESPN_LEAGUES = [
  { slug: 'eng.1', label: 'England - Premier League' },
  { slug: 'eng.2', label: 'England - Championship' },
  { slug: 'eng.3', label: 'England - League One' },
  { slug: 'eng.4', label: 'England - League Two' },
  { slug: 'eng.fa', label: 'England - FA Cup' },
  { slug: 'eng.league_cup', label: 'England - EFL Cup' },
  { slug: 'esp.1', label: 'Spain - La Liga' },
  { slug: 'esp.2', label: 'Spain - Segunda División' },
  { slug: 'esp.copa_del_rey', label: 'Spain - Copa del Rey' },
  { slug: 'ita.1', label: 'Italy - Serie A' },
  { slug: 'ita.2', label: 'Italy - Serie B' },
  { slug: 'ita.coppa_italia', label: 'Italy - Coppa Italia' },
  { slug: 'ger.1', label: 'Germany - Bundesliga' },
  { slug: 'ger.2', label: 'Germany - 2. Bundesliga' },
  { slug: 'ger.dfb_pokal', label: 'Germany - DFB Pokal' },
  { slug: 'fra.1', label: 'France - Ligue 1' },
  { slug: 'fra.2', label: 'France - Ligue 2' },
  { slug: 'fra.coupe_de_france', label: 'France - Coupe de France' },
  { slug: 'ned.1', label: 'Netherlands - Eredivisie' },
  { slug: 'por.1', label: 'Portugal - Primeira Liga' },
  { slug: 'tur.1', label: 'Turkey - Süper Lig' },
  { slug: 'bel.1', label: 'Belgium - Pro League' },
  { slug: 'sco.1', label: 'Scotland - Premiership' },
  { slug: 'gre.1', label: 'Greece - Super League' },
  { slug: 'rus.1', label: 'Russia - Premier League' },
  { slug: 'ukr.1', label: 'Ukraine - Premier League' },
  { slug: 'aut.1', label: 'Austria - Bundesliga' },
  { slug: 'sui.1', label: 'Switzerland - Super League' },
  { slug: 'den.1', label: 'Denmark - Superliga' },
  { slug: 'nor.1', label: 'Norway - Eliteserien' },
  { slug: 'swe.1', label: 'Sweden - Allsvenskan' },
  { slug: 'pol.1', label: 'Poland - Ekstraklasa' },
  { slug: 'cze.1', label: 'Czech Republic - First League' },
  { slug: 'mex.1', label: 'Mexico - Liga MX' },
  { slug: 'usa.1', label: 'USA - MLS' },
  { slug: 'bra.1', label: 'Brazil - Série A' },
  { slug: 'arg.1', label: 'Argentina - Liga Profesional' },
  { slug: 'chi.1', label: 'Chile - Primera División' },
  { slug: 'col.1', label: 'Colombia - Primera A' },
  { slug: 'sau.1', label: 'Saudi Arabia - Pro League' },
  { slug: 'zaf.1', label: 'South Africa - Premier League' },
  { slug: 'aus.1', label: 'Australia - A-League' },
  { slug: 'uefa.champions', label: 'UEFA - Champions League' },
  { slug: 'uefa.europa', label: 'UEFA - Europa League' },
  { slug: 'uefa.europa.conf', label: 'UEFA - Conference League' },
  { slug: 'conmebol.libertadores', label: 'Copa Libertadores' },
  { slug: 'conmebol.sudamericana', label: 'Copa Sudamericana' },
  { slug: 'fifa.world', label: 'FIFA - World Cup' },
  { slug: 'uefa.euro', label: 'UEFA - Euro' },
  { slug: 'uefa.nations', label: 'UEFA - Nations League' },
  { slug: 'caf.nations', label: 'CAF - Africa Cup of Nations' },
  { slug: 'conmebol.america', label: 'CONMEBOL - Copa America' },
  { slug: 'concacaf.gold', label: 'CONCACAF - Gold Cup' },
  { slug: 'afc.asian', label: 'AFC - Asian Cup' },
];

// ─── Helpers ──────────────────────────────────────────────────────────────────
function sleep(ms) { return new Promise(r => setTimeout(r, ms)); }

function isoDate(d) { return d.toISOString().slice(0, 10); }
function espnDate(d) { return isoDate(d).replace(/-/g, ''); }

async function safeFetch(url, retries = 2) {
  for (let i = 0; i <= retries; i++) {
    try {
      const res = await fetch(url, {
        headers: { 'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36' }
      });
      if (res.ok) return res;
      if (i < retries) await sleep(400);
    } catch (e) {
      if (i < retries) await sleep(400);
    }
  }
  return null;
}

// ─── Filter out women's/youth/irrelevant leagues ──────────────────────────────
function isExcludedLeague(leagueName) {
  const lower = (leagueName || '').toLowerCase();
  if (EXCLUDED_LEAGUE_KEYWORDS.some(kw => lower.includes(kw))) return true;
  return EXCLUDED_LEAGUE_PATTERNS.some(re => re.test(lower));
}

// ─── Convert American moneyline odds → decimal odds ───────────────────────────
function amToDec(am) {
  if (am == null || am === '') return null;
  if (typeof am === 'string') {
    const trimmed = am.trim().toUpperCase();
    if (!trimmed) return null;
    if (trimmed === 'EVEN' || trimmed === 'EV') return 2.00;
    am = Number(trimmed);
  }
  if (!Number.isFinite(am) || am === 0) return null;
  if (am > 0) return parseFloat(((am / 100) + 1).toFixed(2));
  return parseFloat(((100 / Math.abs(am)) + 1).toFixed(2));
}

function readSideMoneyline(src, legacyKey, sideKey) {
  return amToDec(
    src?.[legacyKey]?.moneyLine ??
    src?.moneyline?.[sideKey]?.close?.odds ??
    src?.moneyline?.[sideKey]?.current?.odds ??
    src?.moneyline?.[sideKey]?.open?.odds
  );
}

function oddsFromProvider(src) {
  if (!src || typeof src !== 'object') return null;
  const h = readSideMoneyline(src, 'homeTeamOdds', 'home');
  const a = readSideMoneyline(src, 'awayTeamOdds', 'away');
  if (!h || !a) return null;
  const d = readSideMoneyline(src, 'drawOdds', 'draw');
  return { h, d, a, provider: src.provider?.name || 'summary' };
}

// Scoreboard `competitions[0].odds` can be empty while the same event summary
// still publishes provider prices under pickcenter/odds.
function oddsFromSummary(summaryData) {
  const sources = [
    ...(Array.isArray(summaryData?.pickcenter) ? summaryData.pickcenter : []),
    ...(Array.isArray(summaryData?.odds) ? summaryData.odds : [])
  ];
  for (const src of sources) {
    const parsed = oddsFromProvider(src);
    if (parsed) return parsed;
  }
  return null;
}

// Strict list of true elite clubs & top-tier national teams so Blockbuster
// Clash logic (isBigGame) and isBigTeam only fire on genuine heavyweights.
const BIG_TEAMS = [
  'argentina', 'france', 'spain', 'england', 'brazil', 'belgium', 'netherlands', 'portugal',
  'colombia', 'italy', 'uruguay', 'croatia', 'germany', 'morocco', 'switzerland', 'usa',
  'mexico', 'japan', 'senegal', 'denmark', 'austria', 'south korea', 'egypt', 'ivory coast',
  'nigeria', 'algeria', 'cameroon', 'norway', 'turkey',
  'manchester city', 'arsenal', 'liverpool', 'chelsea', 'manchester united',
  'tottenham hotspur', 'newcastle united', 'aston villa',
  'real madrid', 'barcelona', 'atlético madrid', 'athletic club', 'real sociedad',
  'villarreal', 'real betis', 'sevilla',
  'inter milan', 'juventus', 'ac milan', 'napoli', 'roma', 'atalanta', 'lazio', 'fiorentina',
  'bayern munich', 'bayer leverkusen', 'borussia dortmund', 'rb leipzig', 'vfb stuttgart', 'eintracht frankfurt',
  'paris saint-germain', 'monaco', 'marseille', 'olympique lyonnais', 'lyon', 'lille',
  'benfica', 'porto', 'sporting cp', 'ajax', 'psv eindhoven', 'psv', 'feyenoord', 'celtic', 'rangers',
  'galatasaray', 'fenerbahce', 'besiktas', 'al hilal', 'al nassr', 'al ittihad',
  // Greece, Russia, Ukraine, Austria, Switzerland
  'panathinaikos', 'olympiacos', 'aek athens', 'paok',
  'dynamo moscow', 'zenit', 'spartak moscow', 'cska moscow', 'lokomotiv moscow',
  'shakhtar donetsk', 'dynamo kyiv',
  'rapid wien', 'red bull salzburg', 'sturm graz', 'austria wien',
  'young boys', 'fc basel', 'fc zurich',
  // Denmark, Norway, Sweden, Poland, Czech Republic
  'midtjylland', 'fc copenhagen', 'brondby',
  'bodo/glimt', 'molde', 'rosenborg',
  'malmo ff', 'djurgarden', 'aik', 'ifk goteborg',
  'lech poznan', 'legia warsaw',
  'slavia prague', 'sparta prague', 'viktoria plzen',
  // Americas, Africa & Asia-Pacific
  'flamengo', 'palmeiras', 'river plate', 'boca juniors', 'inter miami',
  'colo-colo', 'colo colo', 'universidad de chile', 'universidad catolica',
  'atletico nacional', 'america de cali', 'millonarios', 'independiente santa fe', 'santa fe', 'junior fc', 'atletico junior', 'deportivo cali',
  'mamelodi sundowns', 'orlando pirates', 'kaizer chiefs',
  'sydney fc', 'melbourne city', 'melbourne victory',
  // Second & Lower Divisions
  'leicester city', 'luton town', 'huddersfield town', 'sheffield wednesday',
  'salford city', 'chesterfield', 'tranmere rovers', 'port vale', 'rotherham united',
  'almeria', 'granada', 'girona', 'mallorca', 'las palmas', 'real valladolid',
  'palermo', 'hellas verona', 'cremonese', 'sampdoria', 'empoli',
  'hertha bsc', 'hertha berlin', 'wolfsburg', 'kaiserslautern', 'nurnberg', 'bochum', 'hannover 96', 'st. pauli',
  'saint-etienne', 'montpellier', 'reims', 'metz', 'nantes'
];

const LEAGUE_CHALLENGERS = [
  { match: l => l.includes('premier league') && l.includes('england'), teams: ['brentford', 'brighton', 'nottingham forest', 'crystal palace', 'fulham', 'everton'] },
  { match: l => l.includes('league one'), teams: ['stockport county', 'oxford united', 'bradford city', 'cambridge united', 'leyton orient', 'reading'] },
  { match: l => l.includes('league two'), teams: ['barnet', 'grimsby town', 'walsall', 'york city', 'crewe alexandra', 'gillingham'] },
  { match: l => l.includes('segunda'), teams: ['castellon', 'burgos', 'cordoba', 'eibar', 'sporting gijon', 'sporting de gijon'] },
  { match: l => l.includes('serie b'), teams: ['modena', 'mantova', 'ascoli', 'carrarese', 'avellino', 'pisa'] },
  { match: l => l.includes('2. bundesliga'), teams: ['magdeburg', 'arminia bielefeld', 'heidenheim', 'dynamo dresden'] },
  { match: l => l.includes('ligue 2'), teams: ['nancy', 'dunkerque', 'pau fc', 'annecy', 'red star'] },
  { match: l => l.includes('greece'), teams: ['ofi crete', 'aris'] },
  { match: l => l.includes('russia'), teams: ['krasnodar', 'rubin kazan', 'baltika', 'rostov'] },
  { match: l => l.includes('ukraine'), teams: ['polissya zhytomyr', 'karpaty lviv', 'metalist 1925 kharkiv', 'lnz cherkasy', 'zorya luhansk'] },
  { match: l => l.includes('austria'), teams: ['lask', 'sv ried', 'tsv hartberg'] },
  { match: l => l.includes('switzerland'), teams: ['lugano', 'fc sion', 'st. gallen', 'servette'] },
  { match: l => l.includes('denmark'), teams: ['viborg', 'nordsjaelland', 'odense boldklub', 'agf aarhus'] },
  { match: l => l.includes('norway'), teams: ['viking', 'lillestrom', 'tromso', 'brann'] },
  { match: l => l.includes('sweden'), teams: ['ik sirius', 'hammarby', 'bk hacken', 'vasteras sk', 'if elfsborg'] },
  { match: l => l.includes('poland'), teams: ['gornik zabrze', 'zaglebie lubin', 'piast gliwice', 'pogon szczecin', 'jagiellonia bialystok', 'rakow czestochowa'] },
  { match: l => l.includes('czech'), teams: ['slovan liberec', 'mlada boleslav', 'sigma olomouc', 'jablonec'] },
  { match: l => l.includes('chile'), teams: ['everton de vina del mar', 'coquimbo unido', 'deportes limache', 'palestino'] },
  { match: l => l.includes('colombia'), teams: ['independiente medellin', 'atletico bucaramanga', 'deportes tolima', 'once caldas'] },
  { match: l => l.includes('south africa'), teams: ['amazulu', 'milford fc', 'sekhukhune united', 'stellenbosch'] },
  { match: l => l.includes('australia'), teams: ['wellington phoenix', 'western sydney wanderers', 'macarthur fc', 'auckland fc', 'brisbane roar'] }
];

function normalizeTeamStr(str) {
  return (str || '')
    .toLowerCase()
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .replace(/ø/g, 'o')
    .replace(/ł/g, 'l')
    .replace(/æ/g, 'ae');
}

function matchesTeamToken(teamName, token) {
  const name = normalizeTeamStr(teamName);
  const tok = normalizeTeamStr(token);
  if (!name.includes(tok)) return false;
  const escaped = tok.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  return new RegExp(`(^|[^a-z0-9])${escaped}([^a-z0-9]|$)`, 'i').test(name);
}

const RIVALRY_PAIRS = [
  ['liverpool', 'everton'],
  ['arsenal', 'tottenham hotspur'],
  ['manchester city', 'manchester united'],
  ['crystal palace', 'brighton'],
  ['chelsea', 'fulham'],
  ['chelsea', 'brentford'],
  ['inter milan', 'ac milan'],
  ['roma', 'lazio'],
  ['inter milan', 'juventus'],
  ['juventus', 'torino'],
  ['fiorentina', 'juventus'],
  ['barcelona', 'real madrid'],
  ['real madrid', 'atletico madrid'],
  ['real betis', 'sevilla'],
  ['real sociedad', 'athletic club'],
  ['barcelona', 'espanyol'],
  ['bayern munich', 'borussia dortmund'],
  ['bayern munich', 'bayer leverkusen'],
  ['bayern munich', 'rb leipzig'],
  ['freiburg', 'stuttgart'],
  ['paris saint-germain', 'marseille'],
  ['paris saint-germain', 'paris fc'],
  ['lyon', 'marseille'],
  ['monaco', 'nice'],
  ['lille', 'lens'],
  ['ajax', 'feyenoord'],
  ['psv', 'ajax'],
  ['psv', 'feyenoord'],
  ['benfica', 'porto'],
  ['sporting cp', 'benfica'],
  ['porto', 'sporting cp'],
  ['galatasaray', 'fenerbahce'],
  ['galatasaray', 'besiktas'],
  ['fenerbahce', 'besiktas'],
  ['trabzonspor', 'fenerbahce'],
  ['trabzonspor', 'galatasaray'],
  ['celtic', 'rangers'],
  ['hearts', 'hibernian'],
  ['club brugge', 'anderlecht'],
  ['union saint-gilloise', 'anderlecht'],
  ['standard liege', 'anderlecht'],
  ['olympiacos', 'panathinaikos'],
  ['aek athens', 'paok'],
  ['paok', 'aris'],
  ['spartak moscow', 'cska moscow'],
  ['zenit', 'spartak moscow'],
  ['shakhtar donetsk', 'dynamo kyiv'],
  ['rapid wien', 'austria wien'],
  ['red bull salzburg', 'sturm graz'],
  ['fc basel', 'fc zurich'],
  ['young boys', 'fc basel'],
  ['fc copenhagen', 'brondby'],
  ['fc copenhagen', 'midtjylland'],
  ['rosenborg', 'molde'],
  ['bodo/glimt', 'molde'],
  ['aik', 'djurgarden'],
  ['malmo ff', 'ifk goteborg'],
  ['legia warsaw', 'lech poznan'],
  ['slavia prague', 'sparta prague'],
  ['al hilal', 'al nassr'],
  ['al hilal', 'al ittihad'],
  ['al ahli', 'al ittihad'],
  ['flamengo', 'fluminense'],
  ['flamengo', 'vasco da gama'],
  ['palmeiras', 'corinthians'],
  ['sao paulo', 'corinthians'],
  ['cruzeiro', 'atletico mineiro'],
  ['boca juniors', 'river plate'],
  ['independiente', 'racing club'],
  ['club america', 'guadalajara'],
  ['club america', 'cruz azul'],
  ['club america', 'pumas unam'],
  ['monterrey', 'tigres uanl'],
  ['los angeles fc', 'la galaxy'],
  ['seattle sounders', 'portland timbers'],
  ['inter miami', 'orlando city'],
  ['colo-colo', 'universidad de chile'],
  ['colo-colo', 'universidad catolica'],
  ['atletico nacional', 'millonarios'],
  ['america de cali', 'deportivo cali'],
  ['atletico nacional', 'independiente medellin'],
  ['kaizer chiefs', 'orlando pirates'],
  ['mamelodi sundowns', 'orlando pirates'],
  ['melbourne victory', 'melbourne city'],
  ['sydney fc', 'western sydney wanderers']
];

function isRivalryMatch(homeTeam, awayTeam) {
  return RIVALRY_PAIRS.some(
    ([a, b]) =>
      (matchesTeamToken(homeTeam, a) && matchesTeamToken(awayTeam, b)) ||
      (matchesTeamToken(homeTeam, b) && matchesTeamToken(awayTeam, a))
  );
}

function isBigGame(homeTeam, awayTeam) {
  return BIG_TEAMS.some(t => matchesTeamToken(homeTeam, t)) &&
    BIG_TEAMS.some(t => matchesTeamToken(awayTeam, t));
}

function isGiantVsChallenger(homeTeam, awayTeam, league = '') {
  const l = (league || '').toLowerCase();
  const group = LEAGUE_CHALLENGERS.find(g => g.match(l));
  if (!group) return false;
  const hBig = BIG_TEAMS.some(t => matchesTeamToken(homeTeam, t));
  const aBig = BIG_TEAMS.some(t => matchesTeamToken(awayTeam, t));
  const hChal = group.teams.some(t => matchesTeamToken(homeTeam, t));
  const aChal = group.teams.some(t => matchesTeamToken(awayTeam, t));
  return (hBig && aChal) || (aBig && hChal);
}

function parseFormStr(formStr) {
  if (!formStr || typeof formStr !== 'string') return 50;
  const clean = formStr.toUpperCase().replace(/[^WDL]/g, '');
  if (clean.length === 0) return 50;

  let pts = 0;
  for (const char of clean) {
    if (char === 'W') pts += 3;
    else if (char === 'D') pts += 1;
  }

  return Math.round((pts / (clean.length * 3)) * 100);
}

// ─── Odds substitute: season W-D-L rates + big-team standing ─────────────────
// Used ONLY when the market publishes no 1X2 price. The component keeps the
// same weight as real odds, but its shape comes from data we actually hold:
// the team's season record (win/draw/loss rates) and whether it is a big club.
function isBigTeam(team) {
  const t = (team || '').toLowerCase().trim();
  if (!t) return false;
  return BIG_TEAMS.some(b => t.includes(b));
}

// A fixture is only publishable as a pick when the market actually priced it.
// The season-rates proxy is a modelling aid, not a betting signal — showing it
// produced "Anaitasuna to Win" at 71% against a La Liga side.
function hasMarketOdds(m) {
  return (m.homeOdds || 0) > 0 && (m.awayOdds || 0) > 0;
}

function countsFromRecord(recordStr) {
  if (!recordStr || typeof recordStr !== 'string') return null;
  const parts = recordStr.split('-');
  if (parts.length !== 3) return null;
  const w = parseInt(parts[0], 10) || 0;
  const d = parseInt(parts[1], 10) || 0;
  const l = parseInt(parts[2], 10) || 0;
  const played = w + d + l;
  if (played <= 0) return null;
  return { w, d, l, played, source: 'record' };
}

function countsFromForm(formStr) {
  if (!formStr || typeof formStr !== 'string') return null;
  const clean = formStr.toUpperCase().replace(/[^WDL]/g, '');
  if (!clean) return null;
  return {
    w: (clean.match(/W/g) || []).length,
    d: (clean.match(/D/g) || []).length,
    l: (clean.match(/L/g) || []).length,
    played: clean.length,
    source: 'form'
  };
}

function teamRates(recordStr, formStr) {
  // Season record first (stable), last-5 form as the fallback, null if neither.
  const c = countsFromRecord(recordStr) || countsFromForm(formStr);
  if (!c) return null;
  return {
    winRate: c.w / c.played,
    drawRate: c.d / c.played,
    lossRate: c.l / c.played,
    played: c.played,
    source: c.source
  };
}

// Builds a 1X2 split (percentages) that mirrors what market odds would imply,
// from win/draw/loss rates plus a big-team adjustment.
function oddsProxyFromRates(homeRates, awayRates, homeTeam, awayTeam) {
  const neutral = {
    winRate: 1 / 3, drawRate: 1 / 3, lossRate: 1 / 3,
    played: 0, source: 'neutral'
  };
  const hr = homeRates || neutral;
  const ar = awayRates || neutral;

  // Points per game normalised to 0..1 — win = 3, draw = 1, loss = 0, so a
  // high loss rate directly drags a team's strength down. Big clubs then get
  // a small 15% bump for the pedigree the market would price in.
  const strengthOf = (r, team) =>
    ((r.winRate * 3 + r.drawRate) / 3) * (isBigTeam(team) ? 1.15 : 1.0);

  const hStr = strengthOf(hr, homeTeam) * 1.10; // home advantage
  const aStr = strengthOf(ar, awayTeam) * 0.92;
  const total = hStr + aStr || 1;
  const homeShare = hStr / total;

  // Draws are likelier when the two sides are evenly matched.
  const gap = Math.abs(hStr - aStr) / Math.max(hStr, aStr, 0.01);
  let drawRate = ((hr.drawRate + ar.drawRate) / 2) * (1 - gap * 0.6);
  drawRate = Math.min(0.34, Math.max(0.14, drawRate));

  const pH = homeShare * (1 - drawRate);
  const pA = (1 - homeShare) * (1 - drawRate);
  const sum = pH + drawRate + pA || 1;

  let hPct = (pH / sum) * 100;
  let dPct = (drawRate / sum) * 100;
  let aPct = (pA / sum) * 100;

  // When there is no season record we fall back to last-5 form — but the
  // form block below already carries that exact signal at 40%. Damp the
  // proxy toward neutral so the same five games aren't counted twice.
  if (hr.source !== 'record' || ar.source !== 'record') {
    const damp = 0.5;
    hPct = hPct * (1 - damp) + (100 / 3) * damp;
    dPct = dPct * (1 - damp) + (100 / 3) * damp;
    aPct = aPct * (1 - damp) + (100 / 3) * damp;
  }

  return {
    h: hPct,
    d: dPct,
    a: aPct,
    source: `${hr.source}+${ar.source}`
  };
}

// Count a season series from the historical results themselves. ESPN's summary
// sentence has changed wording over time ("WIM leads series 3-0-2"), and its
// three-letter abbreviations do not map to club names, so scores are the only
// stable source. Each series event carries `competitors` directly on the event
// (there is no competitions[] array), which is why the old reader saw nothing.
function h2hFromSeasonseries(summaryData, homeTeam, awayTeam) {
  const series = summaryData?.seasonseries?.[0];
  const events = Array.isArray(series?.events) ? series.events : [];
  if (events.length === 0) return null;

  const norm = (s) => String(s || '').toLowerCase().trim();
  const sameTeam = (a, b) => {
    const x = norm(a);
    const y = norm(b);
    if (!x || !y) return false;
    return x === y || x.includes(y) || y.includes(x);
  };

  let hWins = 0, aWins = 0, draws = 0;
  let skippedNoTeams = 0, skippedNoScore = 0, skippedUnmapped = 0;
  const recentResults = [];

  for (const event of events) {
    const comps = event?.competitors || event?.competitions?.[0]?.competitors || [];
    const homeComp = comps.find(c => c?.homeAway === 'home');
    const awayComp = comps.find(c => c?.homeAway === 'away');
    if (!homeComp || !awayComp) { skippedNoTeams++; continue; }

    const hScore = parseInt(homeComp.score, 10);
    const aScore = parseInt(awayComp.score, 10);
    if (Number.isNaN(hScore) || Number.isNaN(aScore)) { skippedNoScore++; continue; }

    // Which side of this historical game was our home team?
    const homeIsOurHome = sameTeam(homeComp.team?.displayName || homeComp.team?.name, homeTeam);
    const awayIsOurHome = sameTeam(awayComp.team?.displayName || awayComp.team?.name, homeTeam);
    if (!homeIsOurHome && !awayIsOurHome) { skippedUnmapped++; continue; } // unmappable fixture — skip rather than guess

    const ourHomeScore = homeIsOurHome ? hScore : aScore;
    const ourAwayScore = homeIsOurHome ? aScore : hScore;
    if (ourHomeScore > ourAwayScore) hWins++;
    else if (ourAwayScore > ourHomeScore) aWins++;
    else draws++;

    recentResults.push(`${homeTeam} ${ourHomeScore}-${ourAwayScore} ${awayTeam} (${String(event.date || '').slice(0, 10)})`);
  }

  const total = hWins + aWins + draws;
  if (total === 0) {
    console.warn(`⚠️ H2H unreadable for ${homeTeam} vs ${awayTeam}: ${events.length} series events, 0 counted (noTeams=${skippedNoTeams}, noScore=${skippedNoScore}, unmapped=${skippedUnmapped}) — H2H weight disabled`);
    return null;
  }
  if (total < events.length) {
    console.warn(`⚠️ H2H partial for ${homeTeam} vs ${awayTeam}: counted ${total}/${events.length} (noTeams=${skippedNoTeams}, noScore=${skippedNoScore}, unmapped=${skippedUnmapped})`);
  }

  const parts = [];
  if (hWins > 0) parts.push(`${homeTeam} won ${hWins}`);
  if (aWins > 0) parts.push(`${awayTeam} won ${aWins}`);
  if (draws > 0) parts.push(`${draws} Draw${draws > 1 ? 's' : ''}`);
  const summaryStr = parts.join(', ') + ` of last ${total} meetings. ` + recentResults.slice(0, 5).join(' | ');

  return {
    h: (hWins / total) * 100,
    d: (draws / total) * 100,
    a: (aWins / total) * 100,
    summaryStr
  };
}

function parseH2HStr(summaryData, homeTeam, awayTeam) {
  if (!summaryData) return null;

  // Full ESPN summary payload — the reliable path.
  if (typeof summaryData === 'object') {
    return h2hFromSeasonseries(summaryData, homeTeam, awayTeam);
  }

  // Our own stored summary sentence ("X won 3, 2 Draws of last 5 meetings. ...").
  // Team names carry accents, so match them literally instead of \w.
  const escapeRe = (s) => String(s || '').replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const summaryStr = String(summaryData);

  const countFor = (team) => {
    if (!team) return 0;
    const m = new RegExp(`${escapeRe(team)}\\s+won\\s+(\\d+)`, 'i').exec(summaryStr);
    return m ? parseInt(m[1], 10) : 0;
  };

  const hWins = countFor(homeTeam);
  const aWins = countFor(awayTeam);
  const drawMatch = summaryStr.match(/(\d+)\s+Draws?\b/i);
  const draws = drawMatch ? parseInt(drawMatch[1], 10) : 0;

  const totalMatch = summaryStr.match(/of last (\d+) meetings?/i);
  const total = totalMatch ? parseInt(totalMatch[1], 10) : (hWins + aWins + draws);
  if (total === 0) return null;

  return {
    h: (hWins / total) * 100,
    d: (draws / total) * 100,
    a: (aWins / total) * 100,
    summaryStr
  };
}

// Largest-remainder rounding guarantees displayed Home + Draw + Away === 100%.
function roundPercentsTo100(h, d, a) {
  const total = h + d + a || 1;
  const exact = [(h / total) * 100, (d / total) * 100, (a / total) * 100];
  const floored = exact.map(Math.floor);
  const remainder = 100 - (floored[0] + floored[1] + floored[2]);
  const order = [0, 1, 2].sort((i, j) => (exact[j] - floored[j]) - (exact[i] - floored[i]));
  for (let k = 0; k < remainder; k++) {
    floored[order[k % 3]] += 1;
  }
  return floored;
}

// ─── Prediction engine ────────────────────────────────────────────────────────
function makePrediction(home, away, hOdds, dOdds, aOdds, league, homeFormStr, awayFormStr, summaryData, homeRecord, awayRecord) {
  const hasOdds = hOdds > 0 && aOdds > 0;

  // 1. Odds (40% or 50%)
  // Real market price when published. Otherwise a proxy built from the
  // season W-D-L rates and big-team standing — never a fixed 45/25/30 guess.
  let oddsHp = 45, oddsDp = 25, oddsAp = 30;
  let oddsSource = 'market';
  if (hasOdds) {
    const rawH = 1 / hOdds;
    const rawD = dOdds ? 1 / dOdds : (1 - rawH - (1 / aOdds) > 0 ? 1 - rawH - (1 / aOdds) : 0.25);
    const rawA = 1 / aOdds;
    const total = rawH + rawD + rawA;
    oddsHp = (rawH / total) * 100;
    oddsDp = (rawD / total) * 100;
    oddsAp = (rawA / total) * 100;
  } else {
    const proxy = oddsProxyFromRates(
      teamRates(homeRecord, homeFormStr),
      teamRates(awayRecord, awayFormStr),
      home, away
    );
    oddsHp = proxy.h;
    oddsDp = proxy.d;
    oddsAp = proxy.a;
    oddsSource = `season-rates (${proxy.source})`;
  }

  // 2. Form (Laplace-smoothed so 0% recent form never triggers a 100% vs 0% spike)
  const hForm = parseFormStr(homeFormStr);
  const aForm = parseFormStr(awayFormStr);
  let formHp = 38, formDp = 24, formAp = 38;
  if (hForm !== 50 || aForm !== 50) {
    const denom = hForm + aForm + 50;
    const rawH = ((hForm + 25) / denom) * 100;
    const rawA = ((aForm + 25) / denom) * 100;
    const gap = Math.abs(rawH - rawA);
    formDp = Math.max(16, 30 - (gap * 0.25));
    const winPool = 100 - formDp;
    formHp = (rawH / 100) * winPool;
    formAp = (rawA / 100) * winPool;
  }

  // 3. H2H
  const h2h = parseH2HStr(summaryData, home, away);
  const hasH2H = h2h !== null;

  // 4. Weights (Always sums to 100% — trust real market odds over short-term form)
  const wHome = 0.05;
  let wOdds, wForm, wH2H;
  if (hasOdds) {
    wOdds = hasH2H ? 0.65 : 0.75;
    wForm = hasH2H ? 0.15 : 0.20;
    wH2H = hasH2H ? 0.15 : 0.00;
  } else {
    wOdds = hasH2H ? 0.45 : 0.60;
    wForm = hasH2H ? 0.25 : 0.35;
    wH2H = hasH2H ? 0.25 : 0.00;
  }

  // Home Adv (5%)
  const homeAdvHp = 60, homeAdvDp = 20, homeAdvAp = 20;

  // Final Probabilities
  let fHp = (oddsHp * wOdds) + (formHp * wForm) + (hasH2H ? h2h.h * wH2H : 0) + (homeAdvHp * wHome);
  let fDp = (oddsDp * wOdds) + (formDp * wForm) + (hasH2H ? h2h.d * wH2H : 0) + (homeAdvDp * wHome);
  let fAp = (oddsAp * wOdds) + (formAp * wForm) + (hasH2H ? h2h.a * wH2H : 0) + (homeAdvAp * wHome);

  [fHp, fDp, fAp] = roundPercentsTo100(fHp, fDp, fAp);

  // Decision logic
  const isBig = isBigGame(home, away);
  const maxProb = Math.max(fHp, fDp, fAp);
  const isHomeFav = fHp > fAp || (Math.abs(fHp - fAp) <= 3.0 && hForm >= aForm);
  const fav = isHomeFav ? home : away;
  const favOdds = isHomeFav ? hOdds : aOdds;

  const formGap = Math.abs(hForm - aForm);
  const isFormFav = formGap >= 25 || hForm >= 60 || aForm >= 60;
  const formFav = hForm >= aForm ? home : away;
  const isHomeFormFav = hForm >= aForm;

  // ─── League & Tournament Strategy Engine ──────────────────────────────────────
  // Tailors predictions across 62+ world competitions including UCL, Europa, World Cups & Domestic Leagues
  function determineLeagueStrategy(league, home, away, fHp, fDp, fAp, isBig, hOdds, aOdds, h2h = null, homeFormStr = '', awayFormStr = '') {
    const lStr = (league || '').toLowerCase();
    const prob1X = fHp + fDp;
    const probX2 = fAp + fDp;
    const maxProb = Math.max(fHp, fDp, fAp);

    // Clear odds evaluation (never let market underdog get picked against heavy favorite)
    const hasOdds = hOdds > 0 && aOdds > 0;
    const isHomeOddsFav = hasOdds ? hOdds < aOdds : fHp > fAp;
    const isAwayOddsFav = hasOdds ? aOdds < hOdds : fAp > fHp;
    const oddsGap = hasOdds ? Math.abs(hOdds - aOdds) : 0;
    const isOddsClose = hasOdds ? oddsGap <= 0.40 : Math.abs(fHp - fAp) <= 8;

    // Coin-flip: neither side owns a usable edge. A win-or-draw pick bought here
    // is ~60-65% cover dressed up as a sure thing, and the "favourite" flips
    // between market and model (e.g. 38/21/41 with the home side priced 2.15).
    const isCoinFlip = Math.abs(fHp - fAp) <= 5;

    // Symmetrical Favorite & Edge Determination
    const isAwayFav = (hasOdds && aOdds < hOdds && aOdds <= 2.20) || (fAp >= fHp + 5);
    const isHomeFav = (hasOdds && hOdds < aOdds && hOdds <= 2.20) || (fHp >= fAp + 5);

    const isFriendly = lStr.includes('friendly') || lStr.includes('friendlies');

    // 1. UEFA Champions League
    const isUCL = lStr.includes('champions league') || lStr.includes('uefa.champions');

    // 2. UEFA Europa League & Conference League
    const isEuroCups = lStr.includes('europa') || lStr.includes('conference');

    // 3. South American Continental (Libertadores / Sudamericana)
    const isSouthAmericanCups = lStr.includes('libertadores') || lStr.includes('sudamericana');

    // 4. International Tournaments (World Cup, Euros, AFCON, Copa America, Nations League)
    const isInternational = lStr.includes('fifa') || lStr.includes('world cup') ||
      lStr.includes('nations league') || lStr.includes('euro') ||
      lStr.includes('copa america') || lStr.includes('gold cup') ||
      lStr.includes('africa cup') || lStr.includes('caf.nations') ||
      lStr.includes('asian cup');

    // 5. Domestic Knockout Cups (FA Cup, EFL Trophy, Copa del Rey, DFB Pokal, Coppa Italia, etc.)
    const isDomesticCup = lStr.includes('cup') || lStr.includes('trophy') || lStr.includes('pokal') ||
      lStr.includes('copa del rey') || lStr.includes('coppa italia') ||
      lStr.includes('coupe de france') || lStr.includes('beker') ||
      lStr.includes('taca de portugal');

    // 6. High-Goal Shootout Leagues (Avg > 3.2 goals, Over 1.5 hits in 89-100%)
    const isHighScoring = lStr.includes('eredivisie') || lStr.includes('keuken') ||
      lStr.includes('austria') || lStr.includes('premiership') ||
      lStr.includes('eliteserien') || lStr.includes('allsvenskan') ||
      lStr.includes('superliga') || lStr.includes('pro league') ||
      lStr.includes('ligue 1') || lStr.includes('ligue 2') ||
      lStr.includes('bundesliga') || lStr.includes('switzerland');

    // 7. Defensive / Low-Scoring Grinds (Avg 1.4 - 2.2 goals, Under 3.5 hits 80-100%)
    const isDefensive = lStr.includes('brazil') || lStr.includes('série a') || lStr.includes('serie a - brazil') ||
      lStr.includes('la liga') || lStr.includes('segunda') ||
      lStr.includes('argentina') || lStr.includes('chile') || lStr.includes('colombia') ||
      lStr.includes('afc champions league two') || lStr.includes('greece') || lStr.includes('russia') ||
      lStr.includes('ukraine') || lStr.includes('south africa') || lStr.includes('peru') ||
      lStr.includes('bolivia') || lStr.includes('paraguay') || lStr.includes('uruguay');

    // 8. High-Draw Parity Traps (Draws occur in 35-50% of matches!)
    const isHighDraw = lStr.includes('mls') ||
      lStr.includes('liga mx') ||
      lStr.includes('ekstraklasa') || lStr.includes('first league - czech');

    // 8b. Lower / Second-Tier Leagues (High upset & draw rate — prefer Double Chance or Over 1.5 Goals)
    const isLowerLeague = lStr.includes('championship') || lStr.includes('league one') ||
      lStr.includes('league two') || lStr.includes('national league') ||
      lStr.includes('segunda') || lStr.includes('serie b') ||
      lStr.includes('2. bundesliga') || lStr.includes('ligue 2') ||
      lStr.includes('keuken') || lStr.includes('eerste divisie');

    // 9. Home Fortresses (Home wins/draws in 75-88% of matches)
    const isHomeFortress = lStr.includes('süper lig') || lStr.includes('super lig') ||
      lStr.includes('pro league - saudi') ||
      lStr.includes('saudi') || lStr.includes('primeira liga') ||
      lStr.includes('serie a');

    let recommendation = '';
    let primarySafe = '';
    let strategyAnalysis = '';

    const isMajorTopLeague = lStr.includes('premier league') ||
      (lStr.includes('la liga') && !lStr.includes('2')) ||
      (lStr.includes('serie a') && !lStr.includes('brazil')) ||
      (lStr.includes('bundesliga') && !lStr.includes('2.')) ||
      (lStr.includes('ligue 1')) ||
      isUCL || isEuroCups;
    // ── 0. BLOCKBUSTER CLASHES & FRIENDLIES ──
    if (isFriendly) {
      if ((fHp >= 60 || (hasOdds && hOdds <= 1.55)) && !isAwayFav) {
        recommendation = `${home} to Win (1)`;
        primarySafe = `Safe: 1X (${home} or Draw)`;
        strategyAnalysis = `Club Friendly: Clear Home edge (${fHp}% Win).`;
      } else if ((fAp >= 58 || (hasOdds && aOdds <= 1.55)) && !isHomeFav) {
        recommendation = `${away} to Win (2)`;
        primarySafe = `Safe: X2 (${away} or Draw)`;
        strategyAnalysis = `Club Friendly: Clear Away edge (${fAp}% Win).`;
      } else if (isHomeFav && prob1X >= 64 && !isOddsClose) {
        recommendation = `1X (${home} or Draw)`;
        primarySafe = `Safe: 1X (${home} or Draw)`;
        strategyAnalysis = `Club Friendly: Home Double Chance edge (1X ${prob1X}%).`;
      } else if (isAwayFav && probX2 >= 64 && !isOddsClose) {
        recommendation = `X2 (${away} or Draw)`;
        primarySafe = `Safe: X2 (${away} or Draw)`;
        strategyAnalysis = `Club Friendly: Away Double Chance edge (X2 ${probX2}%).`;
      } else {
        recommendation = `Over 1.5 Goals`;
        primarySafe = `Safe: Over 1.5 Goals`;
        strategyAnalysis = `Club Friendly: Balanced exhibition match — Goals Market (Over 1.5).`;
      }
    } else if (!hasOdds && !isMajorTopLeague) {
      if (isDefensive) {
        recommendation = `Under 3.5 Goals`;
        primarySafe = `Safe: Under 3.5 Goals`;
        strategyAnalysis = `No-Odds Defensive Fixture: Safer Under 3.5 Goals instead of guessing a side.`;
      } else {
        recommendation = `Over 1.5 Goals`;
        primarySafe = `Safe: Over 1.5 Goals`;
        strategyAnalysis = `No-Odds Fixture: Avoids cross-tier form guesses — Goals Market (Over 1.5).`;
      }
    } else if (isBig || isRivalryMatch(home, away)) {
      const noClearBigFav = hasOdds && hOdds > 2.20 && aOdds > 2.20;
      const hFormPct = parseFormStr(homeFormStr);
      const aFormPct = parseFormStr(awayFormStr);
      const favHasColdForm =
        (isHomeOddsFav && hFormPct <= 40 && aFormPct >= 60) ||
        (isAwayOddsFav && aFormPct <= 40 && hFormPct >= 60);
      const formTrap =
        (isHomeOddsFav && (fHp < 50 || aFormPct >= hFormPct + 15)) ||
        (isAwayOddsFav && (fAp < 50 || hFormPct >= aFormPct + 15));
      if (isOddsClose || isCoinFlip || noClearBigFav || favHasColdForm || formTrap) {
        if (isDefensive || isSouthAmericanCups) {
          recommendation = `Under 3.5 Goals`;
          primarySafe = `Safe: Under 3.5 Goals`;
          strategyAnalysis = `Blockbuster Derby (${league}): Heavyweight clash with close odds. Defensive buffer (Under 3.5).`;
        } else {
          recommendation = `Over 1.5 Goals`;
          primarySafe = `Safe: Over 1.5 Goals`;
          strategyAnalysis = `Blockbuster Clash (${league}): Evenly matched titans, goals market is the winning pick (Over 1.5).`;
        }
      } else if (isAwayOddsFav && fAp > fHp) {
        recommendation = `X2 (${away} or Draw)`;
        primarySafe = `Safe: X2 (${away} or Draw)`;
        strategyAnalysis = `Blockbuster Clash (${league}): ${away} leads for market and model (X2 Double Chance - No blind home bias).`;
      } else if (isHomeOddsFav && fHp > fAp) {
        recommendation = `1X (${home} or Draw)`;
        primarySafe = `Safe: 1X (${home} or Draw)`;
        strategyAnalysis = `Blockbuster Clash (${league}): ${home} leads for market and model (1X Double Chance).`;
      } else {
        recommendation = `Over 1.5 Goals`;
        primarySafe = `Safe: Over 1.5 Goals`;
        strategyAnalysis = `Blockbuster Clash (${league}): Market and model disagree on the favourite - Goals Market (Over 1.5).`;
      }
    } else if (isGiantVsChallenger(home, away, league) && !(hasOdds && (hOdds <= 1.28 || aOdds <= 1.28))) {
      const homeLast2 = String(homeFormStr || '').toUpperCase().replace(/[^WDL]/g, '').slice(-2);
      const awayLast2 = String(awayFormStr || '').toUpperCase().replace(/[^WDL]/g, '').slice(-2);
      const toughLast2 = new Set(['LD', 'LL', 'LW']);
      const isToughForm = toughLast2.has(homeLast2) || toughLast2.has(awayLast2);
      const clearAwayGiant = !isToughForm && isAwayOddsFav && fAp >= 55 && (!hasOdds || aOdds <= 1.65);
      const clearHomeGiant = !isToughForm && isHomeOddsFav && fHp >= 55 && (!hasOdds || hOdds <= 1.65);
      if (clearAwayGiant && fAp > fHp) {
        recommendation = `X2 (${away} or Draw)`;
        primarySafe = `Safe: X2 (${away} or Draw)`;
        strategyAnalysis = `Challenging Tier-2 Trip (${league}): Shielded ${away} with X2 Double Chance (no blind direct win).`;
      } else if (clearHomeGiant && fHp > fAp) {
        recommendation = `1X (${home} or Draw)`;
        primarySafe = `Safe: 1X (${home} or Draw)`;
        strategyAnalysis = `Challenging Tier-2 Visit (${league}): Shielded ${home} with 1X Double Chance against stubborn challenger.`;
      } else {
        recommendation = `Under 3.5 Goals`;
        primarySafe = `Safe: Under 3.5 Goals`;
        strategyAnalysis = `Challenging Matchup (${league}): Stubborn challenger vs top club — Under 3.5 Goals buffer.`;
      }
    }

    // ── 1. SPECIALIZED TOURNAMENT LOGIC ──
    else if (isUCL || isEuroCups) {
      if (fHp >= 65 && !isAwayFav) {
        recommendation = `${home} to Win (1)`;
        primarySafe = `Safe: 1X (${home} or Draw)`;
        strategyAnalysis = `European Cup: Heavy Home Favorite (${fHp}% Win).`;
      } else if (fAp >= 60 && !isHomeFav) {
        recommendation = `${away} to Win (2)`;
        primarySafe = `Safe: X2 (${away} or Draw)`;
        strategyAnalysis = `European Cup: Dominant Away Giant (${fAp}% Win).`;
      } else if (isAwayFav && probX2 >= 65) {
        recommendation = `X2 (${away} or Draw)`;
        primarySafe = `Safe: X2 (${away} or Draw)`;
        strategyAnalysis = `European Cup: Compound X2 Advantage for Away Quality (${probX2}%).`;
      } else if (isHomeFav && prob1X >= 65) {
        recommendation = `1X (${home} or Draw)`;
        primarySafe = `Safe: 1X (${home} or Draw)`;
        strategyAnalysis = `European Cup: Compound 1X Advantage for Home (${prob1X}%).`;
      } else {
        recommendation = `Over 1.5 Goals`;
        primarySafe = `Safe: Over 1.5 Goals`;
        strategyAnalysis = `European Cup Strategy: Open Goals Market (Over 1.5).`;
      }
    }

    // ── 2. SOUTH AMERICAN CONTINENTAL & INTERNATIONAL TOURNAMENTS ──
    else if (isSouthAmericanCups || isInternational) {
      // Double chance is only sold on the side the model actually leads, and
      // never in a coin flip. Selling the underdog's win-or-draw (e.g. 1X at
      // 38/21/41) is how tight internationals turned into lost tickets.
      const homeLeads = fHp > fAp;
      const dcCoverage = homeLeads ? prob1X : probX2;
      if (!isCoinFlip && fHp >= 65 && !isAwayFav) {
        recommendation = `${home} to Win (1)`;
        primarySafe = `Safe: 1X (${home} or Draw)`;
        strategyAnalysis = `International/Continental: Strong Host Advantage (${fHp}%).`;
      } else if (!isCoinFlip && fAp >= 60 && !isHomeFav) {
        recommendation = `${away} to Win (2)`;
        primarySafe = `Safe: X2 (${away} or Draw)`;
        strategyAnalysis = `International/Continental: Superior Away Giant (${fAp}%).`;
      } else if (!isCoinFlip && dcCoverage >= 64) {
        recommendation = homeLeads ? `1X (${home} or Draw)` : `X2 (${away} or Draw)`;
        primarySafe = `Safe: ${recommendation}`;
        strategyAnalysis = `International/Continental: Compound ${homeLeads ? '1X' : 'X2'} Coverage (${dcCoverage}%).`;
      } else {
        // No side edge worth selling: use the goals market instead. Low-scoring
        // continental profiles keep the Under 3.5 buffer; open international
        // fixtures get Over 1.5 (the far more reliable side of that market).
        const preferUnder = isDefensive || isSouthAmericanCups;
        recommendation = preferUnder ? `Under 3.5 Goals` : `Over 1.5 Goals`;
        primarySafe = `Safe: ${recommendation}`;
        strategyAnalysis = isCoinFlip
          ? `International/Continental: Coin-flip fixture (${fHp}/${fDp}/${fAp}) - ${recommendation} instead of a thin win-or-draw.`
          : `International/Continental Strategy: Cautious Knockout Context (${recommendation}).`;
      }
    }

    // ── 3. DOMESTIC KNOCKOUT CUPS ──
    else if (isDomesticCup) {
      if (fHp >= 70 && !isAwayFav) {
        recommendation = `${home} to Win (1)`;
        primarySafe = `Safe: 1X (${home} or Draw)`;
        strategyAnalysis = `Domestic Cup: Overwhelming Home Giant (Prob >= 70%).`;
      } else if (fAp >= 65 && !isHomeFav) {
        recommendation = `${away} to Win (2)`;
        primarySafe = `Safe: X2 (${away} or Draw)`;
        strategyAnalysis = `Domestic Cup: Quality Away Giant (Prob >= 65%).`;
      } else if (isAwayFav && probX2 >= 65) {
        recommendation = `X2 (${away} or Draw)`;
        primarySafe = `Safe: X2 (${away} or Draw)`;
        strategyAnalysis = `Domestic Cup Strategy: Away Double Chance (X2 ${probX2}%).`;
      } else if (isHomeFav && prob1X >= 65) {
        recommendation = `1X (${home} or Draw)`;
        primarySafe = `Safe: 1X (${home} or Draw)`;
        strategyAnalysis = `Domestic Cup Strategy: 1X Upset Shield (${prob1X}%).`;
      } else {
        recommendation = `Over 1.5 Goals`;
        primarySafe = `Safe: Over 1.5 Goals`;
        strategyAnalysis = `Domestic Cup Strategy: Open Knockout Action (Over 1.5).`;
      }
    }

    // ── 3b. LOWER / SECOND-TIER LEAGUES (High parity — Double Chance or Over 1.5 Goals) ──
    else if (isLowerLeague) {
      if ((fHp >= 74 || (hasOdds && hOdds <= 1.35)) && !isAwayFav) {
        recommendation = `${home} to Win (1)`;
        primarySafe = `Safe: 1X (${home} or Draw)`;
        strategyAnalysis = `Lower League Heavy Mismatch: Dominant Host (${fHp}% Win).`;
      } else if ((fAp >= 70 || (hasOdds && aOdds <= 1.38)) && !isHomeFav) {
        recommendation = `${away} to Win (2)`;
        primarySafe = `Safe: X2 (${away} or Draw)`;
        strategyAnalysis = `Lower League Heavy Mismatch: Dominant Visitor (${fAp}% Win).`;
      } else if (isAwayFav && probX2 >= 64 && !isOddsClose) {
        recommendation = `X2 (${away} or Draw)`;
        primarySafe = `Safe: X2 (${away} or Draw)`;
        strategyAnalysis = `Lower League Strategy: Away Double Chance Shield (X2 ${probX2}%).`;
      } else if (isHomeFav && prob1X >= 64 && !isOddsClose) {
        recommendation = `1X (${home} or Draw)`;
        primarySafe = `Safe: 1X (${home} or Draw)`;
        strategyAnalysis = `Lower League Strategy: Home Double Chance Shield (1X ${prob1X}%).`;
      } else {
        recommendation = `Over 1.5 Goals`;
        primarySafe = `Safe: Over 1.5 Goals`;
        strategyAnalysis = `Lower League Goals Market: Tight matchup, reliable Over 1.5 hit rate.`;
      }
    }

    // ── 4. DEFENSIVE LEAGUES ──
    else if (isDefensive) {
      if (fHp >= 65 && !isAwayFav) {
        recommendation = `${home} to Win (1)`;
        primarySafe = `Safe: 1X (${home} or Draw)`;
        strategyAnalysis = `Defensive League: Heavy Home Dominance (${fHp}%).`;
      } else if (fAp >= 60 && !isHomeFav) {
        recommendation = `${away} to Win (2)`;
        primarySafe = `Safe: X2 (${away} or Draw)`;
        strategyAnalysis = `Defensive League: Heavy Away Dominance (${fAp}%).`;
      } else if (isAwayFav && probX2 >= 65) {
        recommendation = `X2 (${away} or Draw)`;
        primarySafe = `Safe: X2 (${away} or Draw)`;
        strategyAnalysis = `Defensive League: Away Double Chance (X2 ${probX2}%).`;
      } else if (isHomeFav && prob1X >= 65) {
        recommendation = `1X (${home} or Draw)`;
        primarySafe = `Safe: 1X (${home} or Draw)`;
        strategyAnalysis = `Defensive League: Home Double Chance (1X ${prob1X}%).`;
      } else {
        recommendation = `Under 3.5 Goals`;
        primarySafe = `Safe: Under 3.5 Goals`;
        strategyAnalysis = `Defensive League Strategy: High-confidence Under 3.5 Goals.`;
      }
    }

    // ── 5. HIGH-DRAW LEAGUES ──
    else if (isHighDraw) {
      if (fHp >= 70 && !isAwayFav) {
        recommendation = `${home} to Win (1)`;
        primarySafe = `Safe: 1X (${home} or Draw)`;
        strategyAnalysis = `High-Draw League: Overwhelming Home Favorite (${fHp}%).`;
      } else if (fAp >= 65 && !isHomeFav) {
        recommendation = `${away} to Win (2)`;
        primarySafe = `Safe: X2 (${away} or Draw)`;
        strategyAnalysis = `High-Draw League: Overwhelming Away Favorite (${fAp}%).`;
      } else if (isAwayFav && probX2 >= 62) {
        recommendation = `X2 (${away} or Draw)`;
        primarySafe = `Safe: X2 (${away} or Draw)`;
        strategyAnalysis = `High-Draw League: Away Compound Shield (X2 covers draw ${fDp}%).`;
      } else if (isHomeFav && prob1X >= 62) {
        recommendation = `1X (${home} or Draw)`;
        primarySafe = `Safe: 1X (${home} or Draw)`;
        strategyAnalysis = `High-Draw League: Home Compound Shield (1X covers draw ${fDp}%).`;
      } else {
        recommendation = `Over 1.5 Goals`;
        primarySafe = `Safe: Over 1.5 Goals`;
        strategyAnalysis = `High-Draw League Strategy: Tight match goals market.`;
      }
    }

    // ── 6. HOME FORTRESS LEAGUES (Turkey, Saudi, Portugal, Serie A) ──
    // CRITICAL: Never blindly give 1X to underdogs when an Away giant visits (e.g. Al Nassr)
    else if (isHomeFortress) {
      if (fHp >= 62 && !isAwayFav) {
        recommendation = `${home} to Win (1)`;
        primarySafe = `Safe: 1X (${home} or Draw)`;
        strategyAnalysis = `Home Fortress League: Dominant Host (${fHp}% Win).`;
      } else if (isAwayFav) {
        if (fAp >= 58 || (hasOdds && aOdds <= 1.50)) {
          recommendation = `${away} to Win (2)`;
          primarySafe = `Safe: X2 (${away} or Draw)`;
          strategyAnalysis = `Home Fortress League: Dominant Away Giant overcomes fortress (${away} ${fAp}% Win).`;
        } else {
          recommendation = `X2 (${away} or Draw)`;
          primarySafe = `Safe: X2 (${away} or Draw)`;
          strategyAnalysis = `Home Fortress League: Away Favorite Double Chance (X2 ${probX2}%).`;
        }
      } else if (prob1X >= 64) {
        recommendation = `1X (${home} or Draw)`;
        primarySafe = `Safe: 1X (${home} or Draw)`;
        strategyAnalysis = `Home Fortress League: 1X Home Shield (${prob1X}% Win/Draw).`;
      } else {
        recommendation = `Over 1.5 Goals`;
        primarySafe = `Safe: Over 1.5 Goals`;
        strategyAnalysis = `Home Fortress League: Competitive tie goals market.`;
      }
    }

    // ── 7. HIGH-SCORING LEAGUES ──
    else if (isHighScoring) {
      if (fHp >= 65 && !isAwayFav) {
        recommendation = `${home} to Win (1)`;
        primarySafe = `Safe: 1X (${home} or Draw)`;
        strategyAnalysis = `Goal-Fest League: Dominant Home Team (${fHp}%).`;
      } else if (fAp >= 60 && !isHomeFav) {
        recommendation = `${away} to Win (2)`;
        primarySafe = `Safe: X2 (${away} or Draw)`;
        strategyAnalysis = `Goal-Fest League: Dominant Away Team (${fAp}%).`;
      } else {
        recommendation = `Over 1.5 Goals`;
        primarySafe = `Safe: Over 1.5 Goals`;
        strategyAnalysis = `Goal-Fest League Strategy: Reliable Over 1.5 Goals.`;
      }
    }

    // ── 8. UNIVERSAL BASELINE ──
    else {
      if (fHp >= 65 && !isAwayFav) {
        recommendation = `${home} to Win (1)`;
        primarySafe = `Safe: 1X (${home} or Draw)`;
        strategyAnalysis = `Clear Home Favorite (${fHp}%): Direct Win.`;
      } else if (fAp >= 60 && !isHomeFav) {
        recommendation = `${away} to Win (2)`;
        primarySafe = `Safe: X2 (${away} or Draw)`;
        strategyAnalysis = `Clear Away Favorite (${fAp}%): Direct Win.`;
      } else if (isAwayFav && probX2 >= 64) {
        recommendation = `X2 (${away} or Draw)`;
        primarySafe = `Safe: X2 (${away} or Draw)`;
        strategyAnalysis = `Away Compound Edge (X2 ${probX2}%): Covered.`;
      } else if (isHomeFav && prob1X >= 64) {
        recommendation = `1X (${home} or Draw)`;
        primarySafe = `Safe: 1X (${home} or Draw)`;
        strategyAnalysis = `Home Compound Edge (1X ${prob1X}%): Covered.`;
      } else if (maxProb >= 42) {
        recommendation = `Over 1.5 Goals`;
        primarySafe = `Safe: Over 1.5 Goals`;
        strategyAnalysis = `Competitive Match: Goals Market (Over 1.5).`;
      } else {
        recommendation = `Under 3.5 Goals`;
        primarySafe = `Safe: Under 3.5 Goals`;
        strategyAnalysis = `Balanced Contest: Low-risk Under 3.5 Goals.`;
      }
    }

    // ── ANTI-CONTRADICTION FINAL SANITY GUARD ──
    // Mathematically impossible for a 1/1X pick to stand if Away has overwhelming odds/probability advantage, and vice versa!
    // The model has to lead the side too: the market can call a tight game
    // for the home team while the probabilities point the other way.
    const picksHomeSide = recommendation.startsWith('1X') || recommendation.includes('to Win (1)');
    const picksAwaySide = recommendation.startsWith('X2') || recommendation.includes('to Win (2)');
    if (isAwayFav && fAp >= fHp && picksHomeSide) {
      const allowDirectAway = isLowerLeague
        ? (fAp >= 70 || (hasOdds && aOdds <= 1.38))
        : (fAp >= 60 || (hasOdds && aOdds <= 1.48));
      if (allowDirectAway) {
        recommendation = `${away} to Win (2)`;
        primarySafe = `Safe: X2 (${away} or Draw)`;
        strategyAnalysis = `Corrected Alignment: Away Giant Favoritism (${away} ${fAp}% vs ${home} ${fHp}%).`;
      } else {
        recommendation = `X2 (${away} or Draw)`;
        primarySafe = `Safe: X2 (${away} or Draw)`;
        strategyAnalysis = `Corrected Alignment: Away Compound Edge (X2 ${probX2}%).`;
      }
    } else if (isHomeFav && fHp >= fAp && picksAwaySide) {
      const allowDirectHome = isLowerLeague
        ? (fHp >= 74 || (hasOdds && hOdds <= 1.35))
        : (fHp >= 62 || (hasOdds && hOdds <= 1.48));
      if (allowDirectHome) {
        recommendation = `${home} to Win (1)`;
        primarySafe = `Safe: 1X (${home} or Draw)`;
        strategyAnalysis = `Corrected Alignment: Home Favorite Favoritism (${home} ${fHp}% vs ${away} ${fAp}%).`;
      } else {
        recommendation = `1X (${home} or Draw)`;
        primarySafe = `Safe: 1X (${home} or Draw)`;
        strategyAnalysis = `Corrected Alignment: Home Compound Edge (1X ${prob1X}%).`;
      }
    }

    // ── H2H EVEN-MATCHUP / DRAW-HEAVY GUARD ──
    // If past meetings are tight (e.g. 2W-1D-2W) or draw-heavy (>= 35% draws),
    // shield Direct Win picks with 1X/X2 unless market odds show an extreme mismatch.
    if (h2h && (recommendation.includes('to Win (1)') || recommendation.includes('to Win (2)'))) {
      const h2hEven = Math.abs(h2h.h - h2h.a) <= 20;
      const h2hDrawHeavy = h2h.d >= 35;
      if (h2hEven || h2hDrawHeavy) {
        const pickingHome = recommendation.includes('to Win (1)');
        const extremeMarketOdds = hasOdds && (pickingHome ? hOdds <= 1.38 : aOdds <= 1.38);
        if (!extremeMarketOdds) {
          if (pickingHome && prob1X >= 64) {
            recommendation = `1X (${home} or Draw)`;
            primarySafe = `Safe: 1X (${home} or Draw)`;
            strategyAnalysis = `H2H Balance Guard: ${Math.round(h2h.h)}%/${Math.round(h2h.d)}%/${Math.round(h2h.a)}% past meetings — shielded with 1X.`;
          } else if (!pickingHome && probX2 >= 64) {
            recommendation = `X2 (${away} or Draw)`;
            primarySafe = `Safe: X2 (${away} or Draw)`;
            strategyAnalysis = `H2H Balance Guard: ${Math.round(h2h.h)}%/${Math.round(h2h.d)}%/${Math.round(h2h.a)}% past meetings — shielded with X2.`;
          } else {
            recommendation = `Over 1.5 Goals`;
            primarySafe = `Safe: Over 1.5 Goals`;
            strategyAnalysis = `H2H Balance Guard: Evenly matched series — Goals Market (Over 1.5).`;
          }
        }
      }
    }

    return { recommendation, primarySafe, strategyAnalysis };
  }

  // Decision logic via League-Tailored Strategy Engine
  const { recommendation, primarySafe, strategyAnalysis } = determineLeagueStrategy(
    league, home, away, fHp, fDp, fAp, isBig, hOdds, aOdds, h2h, homeFormStr, awayFormStr
  );

  // Only quote a price when the market actually gave us one — never invent
  // a 1.70 fallback. The app renders "—" when the price is absent.
  const dnbOdds = favOdds ? Math.max(1.30, parseFloat((favOdds * 0.82).toFixed(2))) : null;
  const isUnderVerdict = recommendation.startsWith('Under');
  const isOverVerdict = recommendation.startsWith('Over');
  const isSideVerdict = !isUnderVerdict && !isOverVerdict;
  const dnbLabel = dnbOdds ? `Value: ${fav} Draw No Bet (${dnbOdds})` : `Value: ${fav} Draw No Bet`;
  const prob1X = fHp + fDp;
  const probX2 = fAp + fDp;
  const dcFallback = (fHp >= fAp)
    ? `Value: 1X (${home} or Draw)`
    : `Value: X2 (${away} or Draw)`;

  const option2 = isSideVerdict
    ? dnbLabel
    : (isUnderVerdict
      ? `Value: Under 2.5 Goals`
      : (Math.max(prob1X, probX2) >= 66 ? dcFallback : dnbLabel));

  const option3 = maxProb >= 62
    ? `Risky: ${fav} to WIN by 2+ Goals`
    : (isUnderVerdict ? `Goals: Under 3.5 Total Goals` : `Goals: Over 1.5 Total Goals`);

  const option4 = (!isUnderVerdict && fHp >= 25 && fAp >= 25)
    ? `BTTS: Both Teams To Score - Yes`
    : `BTTS: Both Teams To Score - No`;

  const option5 = isUnderVerdict
    ? `Alternative: ${fav} Draw No Bet${dnbOdds ? ` (${dnbOdds})` : ''}`
    : (isOverVerdict
      ? `Alternative: Over 2.5 Total Goals`
      : `Alternative: ${maxProb >= 55 ? 'Over 2.5 Total Goals' : 'Over 1.5 Total Goals'}`);

  const stakingOptions = [
    primarySafe,
    option2,
    option3,
    option4,
    option5
  ];

  const aiRating = Math.round(fAp - fHp);

  return {
    homeWinProbability: fHp,
    drawProbability: fDp,
    awayWinProbability: fAp,
    oddsRating: aiRating,
    h2hSummary: hasH2H ? h2h.summaryStr : null,
    recommendation,
    analysis: `${strategyAnalysis}\nHomeForm: ${hForm}%, AwayForm: ${aForm}%, BigGame: ${isBig}\nOddsSource: ${oddsSource}`,
    oddsSource,
    stakingOptions
  };
}

// ─── Fetch ESPN fixtures for a single league slug and date string ──────────────
async function fetchEspnLeagueFixtures(slug, dateStr, finishedEventIds = new Set()) {
  const url = `https://site.api.espn.com/apis/site/v2/sports/soccer/${slug}/scoreboard?dates=${dateStr}&limit=100`;
  const res = await safeFetch(url, 1);
  if (!res) return [];
  try {
    const data = await res.json();
    if (!data.events) return [];

    // Persisted FT snapshots need no fresh summary or prediction inputs.
    for (const ev of data.events) {
      if (finishedEventIds.has(String(ev.id))) continue;
      await new Promise(r => setTimeout(r, 1000));
      const summary = await fetchEspnSummary(slug, ev.id);
      if (summary) {
        ev.summaryData = summary;
      }
    }
    return data.events;
  } catch {
    return [];
  }
}

// ─── Fetch ESPN summary for headlines / H2H enrichment ─────────────────────────
async function fetchEspnSummary(leagueSlug, eventId) {
  const url = `https://site.api.espn.com/apis/site/v2/sports/soccer/${leagueSlug}/summary?event=${eventId}`;
  const res = await safeFetch(url, 1);
  if (!res) return null;
  try {
    const data = await res.json();
    return data;
  } catch {
    return null;
  }
}

// ─── Parse a single ESPN event into our match schema ─────────────────────────
function parseEspnEvent(ev, leagueLabel, leagueSlug) {
  const comp = ev.competitions?.[0];
  if (!comp) return null;

  const homeComp = comp.competitors?.find(c => c.homeAway === 'home');
  const awayComp = comp.competitors?.find(c => c.homeAway === 'away');
  if (!homeComp || !awayComp) return null;

  // Status
  const statusType = ev.status?.type || {};
  const state = statusType.state || 'pre';
  const statusName = (statusType.name || '').toUpperCase();
  const statusDetail = (statusType.detail || statusType.description || '').toLowerCase();
  const statusShortRaw = (statusType.shortDetail || '').toLowerCase();

  const isPostponed = statusName.includes('POSTPONED') ||
    statusName.includes('CANCEL') ||
    statusName.includes('SUSPEND') ||
    statusName.includes('DELAY') ||
    statusName.includes('ABANDON') ||
    statusDetail.includes('postponed') ||
    statusDetail.includes('cancel') ||
    statusDetail.includes('suspend') ||
    statusDetail.includes('delay') ||
    statusShortRaw.includes('postp') ||
    statusShortRaw.includes('ppd') ||
    statusShortRaw.includes('canc') ||
    statusShortRaw.includes('susp');

  let status, statusShort;
  if (isPostponed) {
    status = 'postponed';
    statusShort = 'PT';
  } else {
    const completed = statusType.completed || state === 'post';
    const live = state === 'in';
    statusShort = completed ? (statusType.shortDetail || 'FT') : (live ? (statusType.shortDetail || 'LIVE') : 'NS');
    status = completed ? 'finished' : (live ? 'live' : 'notStarted');
  }

  // Scores
  let homeScore = (homeComp.score !== undefined && homeComp.score !== null && homeComp.score !== '')
    ? parseInt(homeComp.score, 10) : null;
  let awayScore = (awayComp.score !== undefined && awayComp.score !== null && awayComp.score !== '')
    ? parseInt(awayComp.score, 10) : null;

  if (isPostponed && homeScore === 0 && awayScore === 0) {
    homeScore = null;
    awayScore = null;
  }

  // Odds
  let hOdds = null, dOdds = null, aOdds = null;
  for (const oddsObj of (Array.isArray(comp.odds) ? comp.odds : [])) {
    const parsed = oddsFromProvider(oddsObj);
    if (parsed) {
      hOdds = parsed.h;
      dOdds = parsed.d;
      aOdds = parsed.a;
      break;
    }
  }
  if (!(hOdds > 0 && aOdds > 0)) {
    const summaryOdds = oddsFromSummary(ev.summaryData);
    if (summaryOdds) {
      hOdds = summaryOdds.h;
      dOdds = summaryOdds.d ?? dOdds;
      aOdds = summaryOdds.a;
    }
  }

  const homeTeam = homeComp.team?.displayName || homeComp.team?.name || '';
  const awayTeam = awayComp.team?.displayName || awayComp.team?.name || '';
  if (!homeTeam || !awayTeam) return null;

  const dateKey = (ev.date || '').slice(0, 10);
  const id = dateKey ? `${homeTeam}-${awayTeam}-${dateKey}`.replace(/\s+/g, '-') : `${homeTeam}-${awayTeam}`.replace(/\s+/g, '-');

  // Form & Records (Points Calculation)
  const homeForm = homeComp.form || '';
  const awayForm = awayComp.form || '';
  // Raw season record ("W-D-L") — used as the odds substitute when the
  // market publishes no 1X2 price.
  const homeRecord = homeComp.records?.[0]?.summary || null;
  const awayRecord = awayComp.records?.[0]?.summary || null;

  const parsePoints = (records) => {
    if (!records || !records[0] || !records[0].summary) return 0;
    const parts = records[0].summary.split('-'); // e.g. "1-3-0" for W-D-L
    if (parts.length === 3) {
      const w = parseInt(parts[0], 10) || 0;
      const d = parseInt(parts[1], 10) || 0;
      return (w * 3) + (d * 1);
    }
    return 0;
  };

  const homePoints = parsePoints(homeComp.records);
  const awayPoints = parsePoints(awayComp.records);

  // AI Prediction & Rating logic
  const ai = makePrediction(homeTeam, awayTeam, hOdds, dOdds, aOdds, leagueLabel, homeForm, awayForm, ev.summaryData, homeRecord, awayRecord);

  // Extract match website link from ESPN links or build canonical URL
  const matchUrl = ev.links?.find(l => l.rel?.includes('summary') || l.rel?.includes('desktop'))?.href
    || (ev.id ? `https://www.espn.com/soccer/match/_/gameId/${ev.id}` : null);

  const homeId = String(homeComp.id || '');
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

  const extractStats = (statistics) => {
    if (!Array.isArray(statistics)) return {};
    const map = {};
    for (const s of statistics) {
      if (s.name && s.displayValue !== undefined) map[s.name] = s.displayValue;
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
  };

  const hStats = extractStats(homeComp.statistics);
  const aStats = extractStats(awayComp.statistics);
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

  return {
    id,
    espnEventId: ev.id,
    homeTeam,
    awayTeam,
    homeLogo: extractTeamLogo(homeComp),
    awayLogo: extractTeamLogo(awayComp),
    league: leagueLabel,
    date: ev.date || new Date().toISOString(),
    status,
    statusShort,
    homeScore: homeScore ?? 0,
    awayScore: awayScore ?? 0,
    homeOdds: hOdds,
    drawOdds: dOdds,
    awayOdds: aOdds,
    oddsRating: ai.oddsRating,
    espnLeagueSlug: leagueSlug, // Internal use
    homeRank: null,
    awayRank: null,
    homeForm,
    awayForm,
    homeRecord,
    awayRecord,
    homePoints,
    awayPoints,
    h2hSummary: ai.h2hSummary,
    matchUrl,
    stats,
    events,
    venue,
    venueName: venueName || null,
    venueCity: venueCity || null,
    attendance,
    seriesSummary,
    referee,
    prediction: {
      homeWinProbability: ai.homeWinProbability,
      drawProbability: ai.drawProbability,
      awayWinProbability: ai.awayWinProbability,
      recommendation: ai.recommendation,
      analysis: ai.analysis,
      stakingOptions: ai.stakingOptions
    }
  };
}

function hasRolledBackGuard(prediction) {
  const analysis = String(prediction?.analysis || '');
  return (
    analysis.includes('Blockbuster Tough-Form Guard') ||
    analysis.includes('Blockbuster Slump Guard') ||
    analysis.includes('Tight-Odds Upset Shield') ||
    analysis.includes('Tight-Odds Form Clash')
  );
}

function freezeFinishedMatches(matches, persistedMatches) {
  const finishedById = new Map();
  for (const m of persistedMatches) {
    if (!m || (m.status !== 'finished' && m.statusShort !== 'FT')) continue;
    if (hasRolledBackGuard(m.prediction)) continue;
    finishedById.set(m.id, m);
  }

  let reused = 0;
  const frozenMatches = matches.map(match => {
    let frozen = finishedById.get(match.id);
    if (!frozen) {
      const legacyId = `${match.homeTeam}-${match.awayTeam}`.replace(/\s+/g, '-');
      const candidate = finishedById.get(legacyId);
      if (candidate && candidate.league === match.league) frozen = candidate;
    }
    if (!frozen) return match;
    reused++;
    // Keep prediction, pre-match odds, and final result locked; only backfill
    // missing post-match telemetry if a Worker FT snapshot saved them as empty.
    return {
      ...frozen,
      stats: frozen.stats ?? match.stats ?? null,
      events: (Array.isArray(frozen.events) && frozen.events.length > 0) ? frozen.events : (match.events ?? []),
      homeScorers: (Array.isArray(frozen.homeScorers) && frozen.homeScorers.length > 0) ? frozen.homeScorers : (match.homeScorers ?? []),
      awayScorers: (Array.isArray(frozen.awayScorers) && frozen.awayScorers.length > 0) ? frozen.awayScorers : (match.awayScorers ?? []),
      referee: frozen.referee ?? match.referee ?? null,
      venue: frozen.venue ?? match.venue ?? null,
      venueName: frozen.venueName ?? match.venueName ?? null,
      venueCity: frozen.venueCity ?? match.venueCity ?? null,
      attendance: frozen.attendance ?? match.attendance ?? null,
      h2hSummary: frozen.h2hSummary ?? match.h2hSummary ?? null,
    };
  });

  return { matches: frozenMatches, reused };
}

// ─── Fetch all fixtures from ESPN for yesterday + today + tomorrow ─────────────
async function fetchAllEspnFixtures(finishedEventIds = new Set()) {
  const now = new Date();
  const dates = [
    espnDate(new Date(now.getTime() - 86400000)), // yesterday
    espnDate(now),                                // today
    espnDate(new Date(now.getTime() + 86400000)), // tomorrow
    espnDate(new Date(now.getTime() + 2 * 86400000)), // day after
    espnDate(new Date(now.getTime() + 3 * 86400000)), // 3 days ahead
    espnDate(new Date(now.getTime() + 4 * 86400000)), // 4 days ahead
    espnDate(new Date(now.getTime() + 5 * 86400000)), // 5 days ahead
    espnDate(new Date(now.getTime() + 6 * 86400000)), // 6 days ahead
  ];

  const matchesMap = new Map();
  let totalFetched = 0;

  for (const league of ESPN_LEAGUES) {
    if (isExcludedLeague(league.label)) continue;

    // Fetch fixtures for all dates in parallel per league
    const allEvents = (await Promise.all(
      dates.map(d => fetchEspnLeagueFixtures(league.slug, d, finishedEventIds))
    )).flat();

    for (const ev of allEvents) {
      if (isExcludedLeague(ev.name || '')) continue;

      const match = parseEspnEvent(ev, league.label, league.slug);
      if (!match) continue;

      // Avoid duplicates - prefer richer record (with odds) if conflict
      if (matchesMap.has(match.id)) {
        const existing = matchesMap.get(match.id);
        if (!existing.homeOdds && match.homeOdds) {
          matchesMap.set(match.id, match);
        }
        continue;
      }

      matchesMap.set(match.id, match);
      totalFetched++;
    }

    await sleep(50); // gentle throttle between leagues
  }

  // Also query scorepanel for key dates to discover unlisted leagues (cups, friendlies, other regional divisions)
  for (const d of dates.slice(0, 3)) {
    try {
      const spUrl = `https://site.api.espn.com/apis/site/v2/sports/soccer/scorepanel?dates=${d}`;
      const spRes = await safeFetch(spUrl, 1);
      if (!spRes) continue;
      const spData = await spRes.json();
      for (const block of (spData.scores || [])) {
        const lName = block.leagues?.[0]?.name || 'Soccer';
        const lSlug = block.leagues?.[0]?.slug || 'soccer';
        if (isExcludedLeague(lName)) continue;
        for (const ev of (block.events || [])) {
          if (isExcludedLeague(ev.name || '')) continue;
          const match = parseEspnEvent(ev, lName, lSlug);
          if (!match) continue;
          if (!matchesMap.has(match.id)) {
            matchesMap.set(match.id, match);
            totalFetched++;
          }
        }
      }
    } catch (_) { }
  }

  console.log(`  ESPN: fetched ${totalFetched} unique matches across leagues`);
  return Array.from(matchesMap.values());
}

// ─── Cloudflare KV Helpers ────────────────────────────────────────────────────
async function getCloudflareKV() {
  if (!CF_ACCOUNT_ID || !CF_API_TOKEN || !CF_KV_NS_ID) return null;
  const url = `https://api.cloudflare.com/client/v4/accounts/${CF_ACCOUNT_ID}/storage/kv/namespaces/${CF_KV_NS_ID}/values/${KV_KEY}`;
  try {
    const res = await fetch(url, { headers: { 'Authorization': `Bearer ${CF_API_TOKEN}` } });
    if (!res.ok) return null;
    return await res.json();
  } catch {
    return null;
  }
}

async function pushToRender(data) {
  try {
    const renderUrl = process.env.RENDER_URL || 'https://ai-football-predictions.onrender.com/api/update';
    const res = await fetch(renderUrl, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: data
    });
    if (res.ok) {
      console.log('  Pushed to Render Live Engine successfully');
    } else {
      console.warn(`  Render push returned status ${res.status}`);
    }
  } catch (err) {
    console.warn('  Render push notice:', err.message);
  }
}

async function pushToCloudflareKV(data) {
  if (!CF_ACCOUNT_ID || !CF_API_TOKEN || !CF_KV_NS_ID) {
    console.log('Skipping CF KV push (missing credentials).');
    return;
  }
  try {
    const url = `https://api.cloudflare.com/client/v4/accounts/${CF_ACCOUNT_ID}/storage/kv/namespaces/${CF_KV_NS_ID}/values/${KV_KEY}`;
    const res = await fetch(url, {
      method: 'PUT',
      headers: { 'Authorization': `Bearer ${CF_API_TOKEN}`, 'Content-Type': 'application/json' },
      body: data
    });
    const json = await res.json();
    if (!json.success) {
      console.warn(`  ⚠️ Cloudflare KV quota or write issue: ${JSON.stringify(json.errors)}`);
      return;
    }
    console.log('  Pushed to Cloudflare KV successfully');
  } catch (err) {
    console.warn('  ⚠️ Cloudflare KV network error:', err.message);
  }
}

// ─── Telegram Broadcasting ────────────────────────────────────────────────────
async function sendTelegramMessage(text) {
  if (!TELEGRAM_BOT_TOKEN || !TELEGRAM_CHAT_ID) return false;
  const url = `https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage`;
  try {
    const res = await fetch(url, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ chat_id: TELEGRAM_CHAT_ID, text, parse_mode: 'Markdown', disable_web_page_preview: true })
    });
    const result = await res.json();
    if (!result.ok) {
      console.warn('Telegram Markdown error, retrying without formatting:', result.description);
      const plainText = text.replace(/[*_`]/g, '');
      const retryRes = await fetch(url, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ chat_id: TELEGRAM_CHAT_ID, text: plainText, disable_web_page_preview: true })
      });
      const retryResult = await retryRes.json();
      return retryResult.ok;
    }
    return true;
  } catch (e) {
    console.error('Error posting to Telegram:', e.message);
    return false;
  }
}

// ─── Telegram message formatting helpers ─────────────────────────────────────
// The digest reads as a bet-slip ticket: monospace so columns line up on phones.
function shortLeague(league) {
  return (league || 'Featured').replace(/^English\s+/i, '').replace(/\s+-\s+/g, ' · ').trim();
}

function confidenceBar(pct) {
  const filled = Math.max(0, Math.min(10, Math.round((pct || 0) / 10)));
  return '█'.repeat(filled) + '░'.repeat(10 - filled);
}

// "Safe: X2 (Milton Keynes Dons or Draw)" → "X2"; "Safe: Over 1.5 Goals" → "Over 1.5"
function shortSafeOption(m) {
  const raw = (m.prediction?.stakingOptions && m.prediction.stakingOptions[0]) || '';
  const text = raw.replace(/^Safe:\s*/i, '').trim();
  const doubleChance = text.match(/^(1X|X2|12)\b/);
  if (doubleChance) return doubleChance[1];
  const goals = text.match(/\b(Over|Under)\s+(\d+\.\d+)/i);
  if (goals) return `${goals[1][0].toUpperCase()}${goals[1].slice(1).toLowerCase()} ${goals[2]}`;
  return text.replace(/\([^)]*\)/g, '').trim().slice(0, 16) || 'High Confidence';
}

// "Milton Keynes Dons to Win (2)" → "Milton Keynes Dons to win"
function shortPick(m) {
  return (m.prediction?.recommendation || 'Direct Win')
    .replace(/\s*\([12]\)$/, '')
    .replace(/\bto Win\b/i, 'to win');
}

function ticketDateTag(digestDate) {
  const WEEKDAYS = ['SUN', 'MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT'];
  const MONTHS = ['JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', 'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC'];
  const d = new Date(`${digestDate}T12:00:00Z`);
  return `${WEEKDAYS[d.getUTCDay()]} ${d.getUTCDate()} ${MONTHS[d.getUTCMonth()]}`;
}

function utcHHMM(iso) {
  const d = new Date(iso);
  const pad = n => String(n).padStart(2, '0');
  return `${pad(d.getUTCHours())}:${pad(d.getUTCMinutes())}`;
}

// The channel publishes the two strongest picks of the day, ranked by the
// model's confidence. Two is the floor, not a cap on how many qualified
// fixtures exist — see selectDigestPicks().
const DIGEST_PICKS_PER_DAY = 2;

function pickConfidence(m) {
  return Math.max(
    m.prediction?.homeWinProbability || 0,
    m.prediction?.awayWinProbability || 0,
    m.prediction?.drawProbability || 0
  );
}

const DEAD_OR_STARTED_STATUSES = new Set([
  'finished', 'live', 'postponed', 'cancelled', 'canceled', 'abandoned', 'suspended', 'awarded', 'walkover'
]);
const DEAD_OR_STARTED_SHORT = new Set([
  'FT', 'AET', 'PEN', 'LIVE', 'HT', '1H', '2H', 'ET', 'BT', 'P',
  'PST', 'POSTP', 'PPD', 'CANC', 'CAN', 'ABD', 'ABAN', 'SUSP', 'AWD', 'WO'
]);

function isUpcomingPlayable(m, nowMs = null) {
  const status = String(m.status || '').toLowerCase().trim();
  const short = String(m.statusShort || '').toUpperCase().trim();
  if (DEAD_OR_STARTED_STATUSES.has(status)) return false;
  if (DEAD_OR_STARTED_SHORT.has(short) || short.includes('POSTP')) return false;
  if (nowMs != null) {
    const kickoffMs = Date.parse(m.date);
    if (!Number.isFinite(kickoffMs) || kickoffMs <= nowMs) return false;
  }
  return true;
}

// Pure selection so the daily card can be tested without hitting Telegram.
// Only genuinely upcoming, priced, non-dead fixtures qualify; never falls back
// to finished/live/postponed games.
function selectDigestPicks(
  matches,
  digestDate = new Date().toISOString().slice(0, 10),
  limit = DIGEST_PICKS_PER_DAY,
  nowMs = null
) {
  const candidatePool = matches.filter(m =>
    m.date &&
    m.date.startsWith(digestDate) &&
    m.prediction &&
    hasMarketOdds(m) &&
    isUpcomingPlayable(m, nowMs)
  );

  if (candidatePool.length === 0) return [];

  candidatePool.sort((a, b) => {
    const probA = pickConfidence(a);
    const probB = pickConfidence(b);
    if (probB !== probA) return probB - probA;
    return Math.abs(b.oddsRating || 0) - Math.abs(a.oddsRating || 0);
  });

  return candidatePool.slice(0, limit);
}

// Renders the ticket-stub card. Monospace so the columns line up on a phone;
// links can't live inside a code block, so the dashboard URL is appended after
// it.
function formatDigestMessage(topPicks, digestDate) {
  const PLAY_STORE_URL = 'https://play.google.com/store/apps/details?id=com.xantechs.predictions&pcampaignid=web_share';
  const dateTag = ticketDateTag(digestDate);
  const rule = '━━━━━━━━━━━━━━━━━━━━';
  const cardTitle = topPicks.length > 1 ? `TOP ${topPicks.length} PICKS` : 'PICK OF THE DAY';

  let msg = '';
  for (let i = 0; i < topPicks.length; i += 2) {
    const chunk = topPicks.slice(i, i + 2);
    msg += '```\n';
    if (i === 0) {
      msg += `🎟 ${cardTitle} · ${dateTag}\n`;
      msg += `${rule}\n`;
    }
    chunk.forEach((m, offset) => {
      const idx = i + offset;
      const time = utcHHMM(m.date);
      const prob = pickConfidence(m);

      msg += `#${idx + 1}  ${(m.homeTeam || '').toUpperCase()}  v  ${(m.awayTeam || '').toUpperCase()}\n` +
        `🏆 ${shortLeague(m.league)} · ⏰ ${time}\n` +
        `🎯 PICK  ${shortPick(m)}\n` +
        `📊 CONF  ${confidenceBar(prob)}  ${prob}%\n` +
        `🛡️ SAFE  ${shortSafeOption(m)}\n` +
        `${rule}\n`;
    });
    msg += '```\n';
    msg += `📲 [View all picks on the app](${PLAY_STORE_URL})\n`;
  }
  return msg.trimEnd();
}

async function postDailyDigestToTelegram(matches, digestDate = new Date().toISOString().slice(0, 10)) {
  if (!TELEGRAM_BOT_TOKEN || !TELEGRAM_CHAT_ID) {
    console.log('Skipping Telegram: Missing TELEGRAM_BOT_TOKEN or TELEGRAM_CHAT_ID');
    return [];
  }

  const topPicks = selectDigestPicks(matches, digestDate, DIGEST_PICKS_PER_DAY, Date.now());

  if (topPicks.length === 0) {
    console.log('No priced matches today to post to Telegram.');
    return [];
  }

  const msg = formatDigestMessage(topPicks, digestDate);

  const ok = await sendTelegramMessage(msg);
  if (ok) {
    console.log(`✅ Posted ${topPicks.length} pick(s) to Telegram (ranked by confidence).`);
    return topPicks.map((m, idx) => ({
      id: m.id,
      homeTeam: m.homeTeam,
      awayTeam: m.awayTeam,
      league: m.league,
      recommendation: m.prediction.recommendation,
      confidence: pickConfidence(m),
      rank: idx + 1,
      isPickOfTheDay: idx === 0,
      date: m.date
    }));
  }
  return [];
}

function evaluatePrediction(rec, hScore, aScore, hTeam, aTeam) {
  const h = parseInt(hScore, 10);
  const a = parseInt(aScore, 10);
  if (isNaN(h) || isNaN(a)) return { result: 'PENDING', isDraw: false };

  const total = h + a;
  const isDraw = (h === a);
  const recStr = rec || '';

  let result = 'UNKNOWN';

  if (recStr.includes('to Win (1)')) {
    result = h > a ? 'WON' : 'LOST';
  } else if (recStr.includes('to Win (2)')) {
    result = a > h ? 'WON' : 'LOST';
  } else if (recStr.includes('or Draw') || recStr.includes('Double Chance') || recStr.includes('1X') || recStr.includes('X2')) {
    const isHome = recStr.includes(hTeam) || recStr.includes('1X');
    const isAway = recStr.includes(aTeam) || recStr.includes('X2');
    if (isHome && !isAway) result = h >= a ? 'WON' : 'LOST';
    else if (isAway && !isHome) result = a >= h ? 'WON' : 'LOST';
    else if (recStr.includes('12')) result = h !== a ? 'WON' : 'LOST';
  } else if (recStr.includes('Over 0.5')) {
    result = total >= 1 ? 'WON' : 'LOST';
  } else if (recStr.includes('Over 1.5')) {
    result = total >= 2 ? 'WON' : 'LOST';
  } else if (recStr.includes('Over 2.5')) {
    result = total >= 3 ? 'WON' : 'LOST';
  } else if (recStr.includes('Over 3.5')) {
    result = total >= 4 ? 'WON' : 'LOST';
  } else if (recStr.includes('Under 1.5')) {
    result = total < 2 ? 'WON' : 'LOST';
  } else if (recStr.includes('Under 2.5')) {
    result = total < 3 ? 'WON' : 'LOST';
  } else if (recStr.includes('Under 3.5')) {
    result = total < 4 ? 'WON' : 'LOST';
  } else if (recStr.includes('Both Teams To Score') || recStr.includes('BTTS')) {
    result = (h > 0 && a > 0) ? 'WON' : 'LOST';
  } else if (recStr.toLowerCase().includes('draw')) {
    result = h === a ? 'WON' : 'LOST';
  }

  return { result, isDraw };
}

async function checkAndPostMatchResults(activePicks, matches, todayResults = [], { silent = false } = {}) {
  if (!activePicks || activePicks.length === 0 || !TELEGRAM_BOT_TOKEN || !TELEGRAM_CHAT_ID) {
    return { remainingPicks: activePicks || [], updatedTodayResults: todayResults };
  }

  const remainingPicks = [];
  const updatedTodayResults = [...todayResults];

  for (const pick of activePicks) {
    const match = matches.find(m => m.id === pick.id);
    // `status` is 'finished' — 'FT' lives in statusShort. Checking only for
    // 'FT' meant picks never resolved and results were never posted.
    const isFinished = match && (match.status === 'finished' || match.statusShort === 'FT');
    if (!isFinished) {
      remainingPicks.push(pick);
      continue;
    }

    const hScore = match.homeScore;
    const aScore = match.awayScore;
    const { result, isDraw } = evaluatePrediction(pick.recommendation, hScore, aScore, match.homeTeam, match.awayTeam);

    const isPod = pick.isPickOfTheDay ? '⭐ *PICK OF THE DAY RESULT* ⭐\n\n' : '🚨 *FULL TIME RESULT* 🚨\n\n';
    let statusLine = '🏁 *FINAL*';
    if (result === 'WON') {
      statusLine = isDraw ? '✅ *RESULT: WON (Draw Covered)*' : '✅ *RESULT: WON*';
    } else if (result === 'LOST') {
      statusLine = isDraw ? '❌ *RESULT: LOST (Match Ended Draw)*' : '❌ *RESULT: LOST*';
    }

    const msg = `${isPod}` +
      `⚽ *${match.homeTeam} ${hScore} - ${aScore} ${match.awayTeam}*\n` +
      `🏆 ${match.league || pick.league || ''}\n\n` +
      `💡 *Our Pick:* ${pick.recommendation}\n` +
      `${statusLine}\n\n` +
      `🌐 [View Full Match Details & Scorecard](https://kwesiwindsurf-crypto.github.io/ai-football-predictions/)\n` +
      `📲 _Check the app for live results & upcoming predictions!_`;

    const success = silent ? true : await sendTelegramMessage(msg);
    if (!success) {
      remainingPicks.push(pick);
    } else {
      console.log(`✅ ${silent ? 'Recorded' : 'Posted'} result for ${match.homeTeam} vs ${match.awayTeam} (${result}, ${hScore}-${aScore})`);
      updatedTodayResults.push({
        id: match.id,
        homeTeam: match.homeTeam,
        awayTeam: match.awayTeam,
        league: match.league || pick.league || '',
        homeScore: hScore,
        awayScore: aScore,
        recommendation: pick.recommendation,
        isPickOfTheDay: !!pick.isPickOfTheDay,
        result,
        isDraw
      });
      await sleep(600);
    }
  }

  return { remainingPicks, updatedTodayResults };
}

async function postDailyDashboardToTelegram(todayResults) {
  if (!todayResults || todayResults.length === 0 || !TELEGRAM_BOT_TOKEN || !TELEGRAM_CHAT_ID) {
    return false;
  }

  const total = todayResults.length;
  const wins = todayResults.filter(r => r.result === 'WON').length;
  const draws = todayResults.filter(r => r.isDraw).length;
  const losses = todayResults.filter(r => r.result === 'LOST').length;
  const decided = wins + losses;
  const winRate = decided > 0 ? Math.round((wins / decided) * 100) : (total > 0 ? Math.round((wins / total) * 100) : 0);

  const dateFormatted = new Date().toLocaleDateString('en-US', {
    weekday: 'long',
    month: 'short',
    day: 'numeric'
  });

  let msg = `📊 *DAILY PERFORMANCE DASHBOARD* 📊\n` +
    `📅 *${dateFormatted}*\n\n` +
    `🎯 *Today's Scorecard:*\n` +
    `✅ *Wins:* ${wins}\n` +
    `🤝 *Draws:* ${draws} match${draws === 1 ? '' : 'es'}\n` +
    `❌ *Losses:* ${losses}\n` +
    `📈 *Accuracy:* ${winRate}% (${wins}/${decided || total})\n\n` +
    `────────────────────\n` +
    `📋 *Matches Breakdown:*\n`;

  for (const r of todayResults) {
    const icon = r.result === 'WON' ? '✅' : r.result === 'LOST' ? '❌' : '🏁';
    const pod = r.isPickOfTheDay ? ' ⭐' : '';
    const drawTag = r.isDraw ? ' (Draw)' : '';
    msg += `• *${r.homeTeam} ${r.homeScore} - ${r.awayScore} ${r.awayTeam}*${pod}\n` +
      `  Pick: ${r.recommendation} ➔ ${icon} *${r.result}*${drawTag}\n`;
  }

  msg += `────────────────────\n` +
    `📲 [View all picks on the app](https://play.google.com/store/apps/details?id=com.xantechs.predictions&pcampaignid=web_share)\n` +
    `🌐 [Top 5 Scorecard](https://kwesiwindsurf-crypto.github.io/ai-football-predictions/)`;

  const success = await sendTelegramMessage(msg);
  if (success) {
    console.log(`✅ Successfully posted Daily Performance Dashboard (${total} matches) to Telegram!`);
    return true;
  }
  return false;
}

function preservePredictionLock(m, existing, isPosted, nowMs = Date.now()) {
  if (!existing || !existing.prediction) return;

  // Only reuse a snapshot that belongs to this exact fixture. ESPN event ids are
  // unique per match, so they are the safe identity check.
  //
  // This used to guess from the analysis text ("Domestic Cup: ..." vs a league
  // name containing "cup"), which rejected every knockout competition whose
  // name lacks the literal word "cup" — EFL Trophy, FA Trophy, Copa del Rey,
  // Coppa Italia, Coupe de France, DFB Pokal — and wiped their pre-match odds
  // as soon as ESPN erased the prices at kickoff.
  const sameFixture = (m.espnEventId != null && existing.espnEventId != null)
    ? String(m.espnEventId) === String(existing.espnEventId)
    : true;

  if (!sameFixture) return;

  const kickedOff = m.status !== 'notStarted' || new Date(m.date).getTime() <= nowMs;
  const oddsErased = m.homeOdds == null && existing.homeOdds != null;

  if (kickedOff || oddsErased || isPosted) {
    // Prediction and prices must come from the same pre-match snapshot. In
    // particular, late prices cannot repair a prediction made without odds.
    m.homeOdds = existing.homeOdds ?? null;
    m.drawOdds = existing.drawOdds ?? null;
    m.awayOdds = existing.awayOdds ?? null;
    m.oddsRating = existing.oddsRating ?? null;
    if (existing.h2hSummary != null) {
      m.h2hSummary = existing.h2hSummary;
    }
    if (hasRolledBackGuard(existing.prediction)) {
      m.prediction = makePrediction(
        m.homeTeam,
        m.awayTeam,
        m.homeOdds,
        m.drawOdds,
        m.awayOdds,
        m.league,
        m.homeForm,
        m.awayForm,
        m.h2hSummary,
        m.homeRecord,
        m.awayRecord
      );
    } else {
      m.prediction = existing.prediction;
    }
  }
  if (!m.matchUrl && existing.matchUrl) m.matchUrl = existing.matchUrl;
}

// ─── Main ─────────────────────────────────────────────────────────────────────
async function main() {
  console.log('Starting ESPN-only scraper...');

  // 0. Load existing KV data so we can preserve predictions & historical matches
  console.log('Loading existing matches from KV to preserve predictions & historical archive...');
  const currentKvData = await getCloudflareKV();
  const existingMatchesMap = new Map();
  if (currentKvData && currentKvData.matchesData && currentKvData.matchesData.matches) {
    for (const m of currentKvData.matchesData.matches) {
      existingMatchesMap.set(m.id, m);
    }
  }

  // Load permanent historical archive from KV
  const historicalMatchesMap = new Map();
  if (currentKvData && Array.isArray(currentKvData.historicalMatches)) {
    for (const hm of currentKvData.historicalMatches) {
      historicalMatchesMap.set(hm.id, hm);
    }
  }

  // Also load local history file if present
  try {
    const localHistPath = path.join(__dirname, '..', 'docs', 'data', 'history.json');
    if (fs.existsSync(localHistPath)) {
      const localHist = JSON.parse(fs.readFileSync(localHistPath, 'utf8'));
      if (Array.isArray(localHist)) {
        for (const hm of localHist) {
          if (!historicalMatchesMap.has(hm.id)) historicalMatchesMap.set(hm.id, hm);
        }
      }
    }
  } catch (_) { }

  const persistedMatches = [...historicalMatchesMap.values(), ...existingMatchesMap.values()];
  const finishedEventIds = new Set(
    persistedMatches
      .filter(m =>
        m &&
        (m.status === 'finished' || m.statusShort === 'FT') &&
        m.espnEventId != null &&
        (m.stats != null || historicalMatchesMap.has(m.id))
      )
      .map(m => String(m.espnEventId))
  );

  console.log(`Fetching fixtures for yesterday → +6 days from ESPN...`);

  const fetchedMatches = await fetchAllEspnFixtures(finishedEventIds);
  const { matches, reused: frozenCount } = freezeFinishedMatches(fetchedMatches, persistedMatches);
  const leagues = new Set(matches.map(m => m.league));

  console.log(`\nTotal: ${matches.length} matches across ${leagues.size} leagues`);
  console.log(`FT freeze: reused ${frozenCount} persisted finished-match snapshots`);
  const dates = [...new Set(matches.map(m => m.date.substring(0, 10)))].sort();
  console.log('Dates included:', dates.join(', '));

  // 2. Enrich yesterday's, today's and live matches (headlines & H2H history)
  console.log('\nEnriching matches happening yesterday, today or live...');
  const today = new Date();
  const todayStr = today.toISOString().slice(0, 10);
  // A late-night run (the 23:59 UTC schedule) previews the NEXT day's
  // fixtures — posting "today" then would only announce finished games.
  const digestDate = today.getUTCHours() >= 18
    ? new Date(today.getTime() + 86400000).toISOString().slice(0, 10)
    : todayStr;
  const yesterday = new Date(today);
  yesterday.setDate(today.getDate() - 1);
  const yesterdayStr = yesterday.toISOString().slice(0, 10);
  // Enrich only unresolved fixtures; FT snapshots must not be recalculated.
  const matchesToEnrich = matches.filter(m =>
    m.status !== 'finished' && m.statusShort !== 'FT' && (
      m.date.startsWith(todayStr) ||
      m.date.startsWith(yesterdayStr) ||
      m.date.startsWith(digestDate) ||
      m.status === 'live'
    ));

  // Process in small batches to avoid spamming the API
  const batchSize = 10;
  for (let i = 0; i < matchesToEnrich.length; i += batchSize) {
    const batch = matchesToEnrich.slice(i, i + batchSize);
    await Promise.all(batch.map(async (m) => {
      const summary = await fetchEspnSummary(m.espnLeagueSlug, m.espnEventId);
      if (!summary) return;

      // -- Head-to-head from ESPN season series -------------------------------
      const h2h = parseH2HStr(summary, m.homeTeam, m.awayTeam);
      m.h2hSummary = h2h ? h2h.summaryStr : null;

      // Recover summary odds if the initial fixture summary request missed them
      if (!(m.homeOdds > 0 && m.awayOdds > 0)) {
        const summaryOdds = oddsFromSummary(summary);
        if (summaryOdds) {
          m.homeOdds = summaryOdds.h;
          m.drawOdds = summaryOdds.d ?? m.drawOdds;
          m.awayOdds = summaryOdds.a;
        }
      }

      // Re-calculate prediction now that we have H2H data (and any recovered odds)
      m.prediction = makePrediction(m.homeTeam, m.awayTeam, m.homeOdds, m.drawOdds, m.awayOdds, m.league, m.homeForm, m.awayForm, m.h2hSummary, m.homeRecord, m.awayRecord);
    }));
  }

  // Coverage line so a silent H2H failure can never hide again.
  const h2hCoverage = matches.filter(m => m.h2hSummary).length;
  console.log(`H2H: ${h2hCoverage}/${matches.length} fixtures have head-to-head history`);

  // Clean up internal slug before upload
  matches.forEach(m => delete m.espnLeagueSlug);

  // -- Refresh vs. Lock Predictions --
  // A prediction is LOCKED once its match has kicked off: ESPN erases the
  // odds at kickoff, so recomputing then would use incomplete data. Picks
  // already posted to Telegram are locked too. Anything that has not
  // started is refreshed with the latest odds on every run.
  const postedPickIds = new Set();
  if (currentKvData) {
    if (Array.isArray(currentKvData.activeTelegramPicks)) {
      for (const p of currentKvData.activeTelegramPicks) {
        if (p && p.id) postedPickIds.add(p.id);
      }
    } else if (currentKvData.activeTelegramPick && currentKvData.activeTelegramPick.id) {
      postedPickIds.add(currentKvData.activeTelegramPick.id);
    }
  }
  const nowMs = Date.now();

  for (const m of matches) {
    let existing = existingMatchesMap.get(m.id);
    if (!existing) {
      // Fallback for older legacy IDs without date suffix, strictly validating league matches
      const legacyId = `${m.homeTeam}-${m.awayTeam}`.replace(/\s+/g, '-');
      const candidate = existingMatchesMap.get(legacyId);
      if (candidate && candidate.league === m.league) {
        existing = candidate;
      }
    }
    preservePredictionLock(m, existing, postedPickIds.has(m.id), nowMs);
  }

  // Odds integrity net ---------------------------------------------------------
  // ESPN erases the prices at kickoff, so a pre-match snapshot must never be
  // lost. Whatever path dropped it (lock guard, freeze, merge), any match that
  // had odds in KV and comes back without them is repaired here and reported.
  const oddsRepairs = [];
  for (const m of matches) {
    const existing = existingMatchesMap.get(m.id);
    if (!existing || existing.homeOdds == null) continue;
    if (m.homeOdds != null) continue;
    // Only repair the same fixture — event ids are unique per match.
    if (existing.espnEventId != null && m.espnEventId != null &&
      String(existing.espnEventId) !== String(m.espnEventId)) continue;

    m.homeOdds = existing.homeOdds;
    m.drawOdds = existing.drawOdds ?? null;
    m.awayOdds = existing.awayOdds ?? null;
    if (existing.oddsRating != null) m.oddsRating = existing.oddsRating;
    if (existing.prediction) m.prediction = existing.prediction;
    oddsRepairs.push(`${m.homeTeam} v ${m.awayTeam}`);
  }
  if (oddsRepairs.length > 0) {
    console.warn(`⚠️ Odds integrity: restored ${oddsRepairs.length} pre-match price snapshot(s)`);
    console.warn(`   ${oddsRepairs.slice(0, 8).join(' | ')}${oddsRepairs.length > 8 ? ' | …' : ''}`);
  }

  // 3. Telegram Broadcast & Result Monitoring
  const FORCE_TELEGRAM = process.env.FORCE_TELEGRAM === 'true' || process.argv.includes('--push-telegram');
  const FORCE_DASHBOARD = process.env.FORCE_DASHBOARD === 'true' || process.argv.includes('--post-dashboard');
  // Channel policy: the top two picks of the day, and nothing else. Match
  // results are still evaluated internally (they feed the archive and
  // prediction locking), but the FT messages and the daily dashboard are not
  // broadcast. Set POST_RESULTS=true (or --post-results) to restore them.
  const POST_RESULTS = process.env.POST_RESULTS === 'true' || process.argv.includes('--post-results');

  let lastTelegramPostDate = null;
  let lastDashboardDate = null;
  let activeTelegramPicks = [];
  let todayResults = [];

  if (currentKvData) {
    if (currentKvData.lastTelegramPostDate) lastTelegramPostDate = currentKvData.lastTelegramPostDate;
    if (currentKvData.lastDashboardDate) lastDashboardDate = currentKvData.lastDashboardDate;
    if (Array.isArray(currentKvData.activeTelegramPicks)) {
      activeTelegramPicks = currentKvData.activeTelegramPicks;
    } else if (currentKvData.activeTelegramPick) {
      activeTelegramPicks = [currentKvData.activeTelegramPick];
    }
    // Only keep todayResults if they are from today
    if (Array.isArray(currentKvData.todayResults) && currentKvData.lastTelegramPostDate === todayStr) {
      todayResults = currentKvData.todayResults;
    }
  }

  // A. Evaluate finished active picks. Results are recorded for the archive;
  //    the FT message itself is only sent when POST_RESULTS is enabled.
  if (activeTelegramPicks.length > 0) {
    console.log(`\nChecking results for ${activeTelegramPicks.length} active Telegram pick(s)...`);
    const { remainingPicks, updatedTodayResults } = await checkAndPostMatchResults(
      activeTelegramPicks, matches, todayResults, { silent: !POST_RESULTS }
    );
    activeTelegramPicks = remainingPicks;
    todayResults = updatedTodayResults;
  }

  // B. Post Daily Dashboard when all today's matches have concluded.
  // Runs BEFORE the digest: the digest resets todayResults for the new day,
  // and with a 23:59 run today's results are only ready right now.
  const remainingTodayPicks = activeTelegramPicks.filter(p => p.date && p.date.startsWith(todayStr));
  const shouldPostDashboard = (todayResults.length > 0 && remainingTodayPicks.length === 0 && lastDashboardDate !== todayStr) || (FORCE_DASHBOARD && todayResults.length > 0);

  if (POST_RESULTS && shouldPostDashboard) {
    console.log(`\nAll today's matches have finished! Posting Daily Performance Dashboard...`);
    const dashboardSent = await postDailyDashboardToTelegram(todayResults);
    if (dashboardSent) {
      lastDashboardDate = todayStr;
    }
  }

  // C. Post the daily Pick of the Day once per day (or if forced)
  if (lastTelegramPostDate !== digestDate || FORCE_TELEGRAM) {
    console.log(`\nNew day detected! Attempting to post today's top picks to Telegram...`);
    const newActivePicks = await postDailyDigestToTelegram(matches, digestDate);
    if (newActivePicks && newActivePicks.length > 0) {
      const existingIds = new Set(activeTelegramPicks.map(p => p.id));
      for (const p of newActivePicks) {
        if (!existingIds.has(p.id)) {
          activeTelegramPicks.push(p);
        }
      }
      lastTelegramPostDate = digestDate; // Update flag ONLY on successful post
      todayResults = []; // Reset results for new day
      lastDashboardDate = null;
    }
  } else {
    console.log(`\nTelegram: Already posted today's digest (${digestDate}). Active picks being monitored: ${activeTelegramPicks.length}`);
  }

  // Prune any picks older than 48 hours to avoid indefinite buildup
  const twoDaysAgo = new Date(Date.now() - 48 * 3600 * 1000).toISOString();
  activeTelegramPicks = activeTelegramPicks.filter(p => !p.date || p.date >= twoDaysAgo);

  // 3.5. Fetch full table standings for major competitions
  console.log('\nFetching live standings across major competitions...');
  const standingsByLeague = [];
  const MAJOR_STANDINGS_SLUGS = [
    { slug: 'eng.1', name: 'Premier League', logo: 'https://a.espncdn.com/i/leaguelogos/soccer/500/23.png', id: 1 },
    { slug: 'esp.1', name: 'La Liga', logo: 'https://a.espncdn.com/i/leaguelogos/soccer/500/15.png', id: 2 },
    { slug: 'ita.1', name: 'Serie A', logo: 'https://a.espncdn.com/i/leaguelogos/soccer/500/12.png', id: 3 },
    { slug: 'ger.1', name: 'Bundesliga', logo: 'https://a.espncdn.com/i/leaguelogos/soccer/500/10.png', id: 4 },
    { slug: 'fra.1', name: 'Ligue 1', logo: 'https://a.espncdn.com/i/leaguelogos/soccer/500/9.png', id: 5 },
    { slug: 'ned.1', name: 'Eredivisie', logo: 'https://a.espncdn.com/i/leaguelogos/soccer/500/11.png', id: 6 },
    { slug: 'por.1', name: 'Primeira Liga', logo: 'https://a.espncdn.com/i/leaguelogos/soccer/500/14.png', id: 7 },
    { slug: 'tur.1', name: 'Süper Lig', logo: 'https://a.espncdn.com/i/leaguelogos/soccer/500/18.png', id: 8 },
    { slug: 'usa.1', name: 'Major League Soccer', logo: 'https://a.espncdn.com/i/leaguelogos/soccer/500/19.png', id: 9 },
    { slug: 'sau.1', name: 'Saudi Pro League', logo: 'https://a.espncdn.com/i/leaguelogos/soccer/500/2800.png', id: 10 }
  ];

  for (const item of MAJOR_STANDINGS_SLUGS) {
    try {
      const sRes = await safeFetch(`https://site.api.espn.com/apis/v2/sports/soccer/${item.slug}/standings`, 1);
      if (sRes && sRes.ok) {
        const sData = await sRes.json();
        const children = sData.children || [];
        if (children.length > 0) {
          const entries = children[0].standings?.entries || [];
          const standings = [];
          for (const entry of entries) {
            const team = entry.team || {};
            const stats = entry.stats || [];
            const getStat = (n) => {
              const st = stats.find(s => s.name === n || s.type === n);
              return st ? (st.value || 0) : 0;
            };
            const logos = team.logos || [];
            const logo = logos.length > 0 ? (logos[0].href || '') : '';

            standings.push({
              rank: getStat('rank') || (standings.length + 1),
              name: team.displayName || team.name || 'Team',
              logo,
              points: getStat('points'),
              goalsDiff: getStat('pointDifferential'),
              played: getStat('gamesPlayed'),
              win: getStat('wins'),
              draw: getStat('ties'),
              lose: getStat('losses')
            });
          }
          standings.sort((a, b) => a.rank - b.rank);
          standingsByLeague.push({
            id: item.id,
            name: item.name,
            logo: item.logo,
            standings
          });
        }
      }
    } catch (_) { }
  }
  console.log(`  Fetched full table standings for ${standingsByLeague.length} competitions.`);

  // 4. Accumulate permanent historical matches for the website (days ++)
  for (const m of matches) {
    if (m.status === 'finished' || m.statusShort === 'FT') {
      historicalMatchesMap.set(m.id, m);
    }
  }
  for (const em of existingMatchesMap.values()) {
    if (em.status === 'finished' || em.statusShort === 'FT') {
      if (!historicalMatchesMap.has(em.id)) {
        historicalMatchesMap.set(em.id, em);
      }
    }
  }

  const historicalMatches = Array.from(historicalMatchesMap.values());
  historicalMatches.sort((a, b) => new Date(b.date) - new Date(a.date));
  console.log(`\n  Permanent historical archive: ${historicalMatches.length} total matches preserved for the website.`);

  function buildAllTimeStats(historicalMatches) {
    const decided = [];
    for (const m of historicalMatches) {
      if (!m || (m.status !== 'finished' && m.statusShort !== 'FT')) continue;
      const rec = m.prediction?.recommendation;
      if (!rec) continue;
      const ev = evaluatePrediction(rec, m.homeScore, m.awayScore, m.homeTeam, m.awayTeam);
      if (ev.result !== 'WON' && ev.result !== 'LOST') continue;
      let odds = 1.85;
      const rl = rec.toLowerCase();
      if (rl.includes('to win (1)') && m.homeOdds > 1) odds = m.homeOdds;
      else if (rl.includes('to win (2)') && m.awayOdds > 1) odds = m.awayOdds;
      else if (rl.includes('draw') && !rl.includes('or draw') && m.drawOdds > 1) odds = m.drawOdds;
      else if (rl.startsWith('1x') && m.homeOdds > 1 && m.drawOdds > 1) {
        const imp = 1 / m.homeOdds + 1 / m.drawOdds;
        if (imp > 0) odds = Number(Math.min(5, Math.max(1.05, 1 / imp)).toFixed(2));
      } else if (rl.startsWith('x2') && m.awayOdds > 1 && m.drawOdds > 1) {
        const imp = 1 / m.awayOdds + 1 / m.drawOdds;
        if (imp > 0) odds = Number(Math.min(5, Math.max(1.05, 1 / imp)).toFixed(2));
      }
      decided.push({
        id: m.id,
        homeTeam: m.homeTeam,
        awayTeam: m.awayTeam,
        homeScore: m.homeScore,
        awayScore: m.awayScore,
        pick: rec,
        conf: pickConfidence(m),
        hasOdds: (m.homeOdds || 0) > 0 && (m.awayOdds || 0) > 0,
        date: m.date,
        league: m.league || '',
        won: ev.result === 'WON',
        odds,
        profit: ev.result === 'WON' ? Number((odds - 1).toFixed(2)) : -1.0,
      });
    }

    decided.sort((a, b) => new Date(a.date) - new Date(b.date));

    let wins = 0;
    let losses = 0;
    let netProfit = 0;
    let oddsSum = 0;
    const leagueMap = new Map();
    const allPoints = [];

    for (let i = 0; i < decided.length; i++) {
      const d = decided[i];
      if (d.won) wins++;
      else losses++;
      netProfit += d.profit;
      oddsSum += d.odds;
      if (d.league) {
        const cur = leagueMap.get(d.league) || { wins: 0, losses: 0 };
        if (d.won) cur.wins++;
        else cur.losses++;
        leagueMap.set(d.league, cur);
      }
      const total = i + 1;
      allPoints.push({
        date: d.date,
        cumulativeUnits: Number(netProfit.toFixed(2)),
        runningWinRate: Number(((wins / total) * 100).toFixed(1)),
        totalBets: total,
      });
    }

    const settledBets = wins + losses;
    const winRate = settledBets > 0 ? Number(((wins / settledBets) * 100).toFixed(1)) : 0;
    const roi = settledBets > 0 ? Number(((netProfit / settledBets) * 100).toFixed(1)) : 0;
    const averageOdds = settledBets > 0 ? Number((oddsSum / settledBets).toFixed(2)) : 0;

    let currentStreak = 0;
    if (decided.length > 0) {
      const lastWon = decided[decided.length - 1].won;
      for (let i = decided.length - 1; i >= 0; i--) {
        if (decided[i].won === lastWon) currentStreak++;
        else break;
      }
      if (!lastWon) currentStreak = -currentStreak;
    }

    const recentForm = decided.slice(-5).reverse().map(d => (d.won ? 'W' : 'L'));

    const topWinningLeagues = Array.from(leagueMap.entries())
      .filter(([, v]) => v.wins > 0)
      .map(([league, v]) => ({
        league,
        wins: v.wins,
        losses: v.losses,
        winRate: Number(((v.wins / (v.wins + v.losses)) * 100).toFixed(1)),
      }))
      .sort((a, b) => (b.wins - a.wins) || (b.winRate - a.winRate))
      .slice(0, 7);

    // Sample up to 40 progression points evenly so the file stays < 4 KB
    let progression = allPoints;
    if (allPoints.length > 40) {
      progression = [];
      const step = (allPoints.length - 1) / 39;
      for (let i = 0; i < 40; i++) {
        progression.push(allPoints[Math.round(i * step)]);
      }
    }

    // Top 2 free picks per day for the last 20 days so All-Time -> Your Picks
    // shows the full recent free pick track record (~40 picks, ~6 KB).
    const byDay = new Map();
    for (const d of decided) {
      if (!d.hasOdds || !d.date) continue;
      const day = String(d.date).slice(0, 10);
      if (!byDay.has(day)) byDay.set(day, []);
      byDay.get(day).push(d);
    }
    const recentFreePicks = [];
    const sortedDays = Array.from(byDay.keys()).sort((a, b) => b.localeCompare(a)).slice(0, 20);
    for (const day of sortedDays) {
      const dayPicks = byDay.get(day).sort((a, b) => b.conf - a.conf).slice(0, 2);
      for (const p of dayPicks) {
        recentFreePicks.push({
          id: p.id,
          homeTeam: p.homeTeam,
          awayTeam: p.awayTeam,
          league: p.league,
          date: p.date,
          pick: p.pick,
          odds: p.odds,
          homeScore: p.homeScore,
          awayScore: p.awayScore,
          status: p.won ? 'won' : 'lost',
          profit: p.profit,
        });
      }
    }

    return {
      updatedAt: new Date().toISOString(),
      settledBets,
      wins,
      losses,
      voids: 0,
      winRate,
      netProfit: Number(netProfit.toFixed(2)),
      roi,
      averageOdds,
      currentStreak,
      recentForm,
      topWinningLeagues,
      progression,
      recentFreePicks,
    };
  }

  // Write history to docs/data/history.json for persistent Git storage
  try {
    const docsDataDir = path.join(__dirname, '..', 'docs', 'data');
    if (!fs.existsSync(docsDataDir)) fs.mkdirSync(docsDataDir, { recursive: true });
    const historyFilePath = path.join(docsDataDir, 'history.json');
    fs.writeFileSync(historyFilePath, JSON.stringify(historicalMatches, null, 2));
    console.log(`  Updated ${historyFilePath}`);
    const statsFilePath = path.join(docsDataDir, 'alltime_stats.json');
    fs.writeFileSync(statsFilePath, JSON.stringify(buildAllTimeStats(historicalMatches)));
    console.log(`  Updated ${statsFilePath}`);
  } catch (err) {
    console.warn('  Could not write docs/data/history.json:', err.message);
  }

  // Mobile app data: ONLY rolling 7-day fixtures and standings (strips 3.6MB historical archive)
  const appData = JSON.stringify({
    matchesData: {
      lastUpdated: new Date().toISOString(),
      scrapedBy: 'espn-only',
      matches // Rolling 7-day window for the Flutter app
    },
    standingsData: {
      lastUpdated: new Date().toISOString(),
      standingsByLeague
    },
    lastTelegramPostDate,
    lastDashboardDate,
    activeTelegramPicks,
    todayResults,
    // Visibility for the nightly health check: how many pre-match price
    // snapshots had to be repaired because something dropped them.
    oddsIntegrity: {
      repaired: oddsRepairs.length,
      checkedAt: new Date().toISOString()
    }
  });

  console.log('\nPushing to Render Live Engine...');
  await pushToRender(appData);

  console.log('\nPushing to Cloudflare KV...');
  await pushToCloudflareKV(appData);
  console.log(`Done! Pushed clean ${matches.length} rolling matches to Render & Cloudflare KV.`);
}

// Importing this module must never scrape or push: the backtest replays the
// prediction engine offline, and only `node scraper.mjs` runs the pipeline.
export { makePrediction, parseH2HStr, h2hFromSeasonseries, evaluatePrediction, freezeFinishedMatches, preservePredictionLock, oddsFromSummary, amToDec, ESPN_LEAGUES, postDailyDigestToTelegram, checkAndPostMatchResults, selectDigestPicks, pickConfidence, formatDigestMessage, DIGEST_PICKS_PER_DAY };

const isDirectRun = !!process.argv[1] &&
  import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href;

if (isDirectRun) {
  main().catch(e => { console.error('Fatal:', e); process.exit(1); });
}
