// Logic tests for the suggestion strip: loads the real Predict.js data
// layer in a vm context (same values QML sees) and checks ranking,
// case handling, and the tracked-word suggestion rules mirrored from
// Osk.qml's refreshSuggestions().
const fs = require("fs");
const vm = require("vm");
const path = require("path");

const ctx = {};
vm.createContext(ctx);
vm.runInContext(
  fs.readFileSync(path.join(__dirname, "..", "shell", "ekollof.osk", "Predict.js"), "utf8"),
  ctx
);

function eq(actual, expected, what) {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a !== e) {
    console.error(`FAIL ${what}: got ${a}, want ${e}`);
    process.exit(1);
  }
}

// Frequency order: most common completion first (from en_50k corpus order).
eq(ctx.suggest("th", 3), ["the", "that", "this"], "th ranking");
eq(ctx.suggest("the", 3), ["the", "there", "they"], "exact word ranks by frequency");
eq(ctx.suggest("HEL", 3), ["help", "hello", "hell"], "case-insensitive prefix");
eq(ctx.suggest("t", 3), [], "single char suggests nothing");
eq(ctx.suggest("xyzq", 3), [], "unknown prefix suggests nothing");
eq(ctx.has("hello"), true, "has(hello)");
eq(ctx.has("HELLO"), true, "has is case-insensitive");
eq(ctx.has("hell"), true, "has finds a word a longer one outranks");
eq(ctx.has("an"), true, "has(an) is not the first completion");
eq(ctx.has("xyzq"), false, "has(xyzq)");
eq(ctx.suggest("th\n", 3), [], "newline prefix suggests nothing");
eq(ctx.suggest("th ", 3), [], "space prefix suggests nothing");
if (!(ctx.wordCount() > 40000)) {
  console.error(`FAIL wordCount too small: ${ctx.wordCount()}`);
  process.exit(1);
}

// Mirror of Osk.qml refreshSuggestions(): fetch one extra, drop the
// exact-word echo wherever it ranks, cap at three.
function stripSuggestions(currentWord) {
  if (currentWord.length < 2)
    return [];
  const lower = currentWord.toLowerCase();
  return ctx
    .suggest(currentWord, 4)
    .filter(w => w.toLowerCase() !== lower)
    .slice(0, 3);
}
eq(stripSuggestions("hel"), ["help", "hello", "hell"], "hel strip");
eq(stripSuggestions("hell"), ["hello", "heller", "hellhole"], "hell drops the exact-word echo wherever it ranks");
eq(stripSuggestions("hello"), [], "completed word suggests nothing");
eq(stripSuggestions("h"), [], "one char suggests nothing");

// Mirror of Osk.qml commitSuggestion()'s casing: a typed leading capital
// carries over to the committed word; all-lowercase stays lowercase.
// Mirror of Osk.qml applyCase(): one leading capital capitalises the
// suggestion; an all-uppercase prefix longer than one letter commits
// in capitals.
function isUpperChar(ch) {
  if (!ch)
    return false;
  const c = ch.charCodeAt(0);
  return (c >= 65 && c <= 90) || (c >= 0xC0 && c <= 0xDE && c !== 0xD7);
}
function commitText(currentWord, word) {
  if (!currentWord || !word)
    return word;
  let allUpper = currentWord.length > 1;
  for (let i = 0; i < currentWord.length; i++) {
    if (!isUpperChar(currentWord[i])) {
      allUpper = false;
      break;
    }
  }
  if (allUpper)
    return word.toUpperCase();
  if (isUpperChar(currentWord[0]))
    return word[0].toUpperCase() + word.slice(1);
  return word;
}
eq(commitText("Hel", "hello"), "Hello", "typed capital carries to commit");
eq(commitText("hel", "hello"), "hello", "lowercase commit stays lowercase");
eq(commitText("HEL", "hello"), "HELLO", "all-caps prefix commits in capitals");
eq(commitText("H", "hello"), "Hello", "a single capital does not shout the word");
eq(stripSuggestions("Hel"), ["help", "hello", "hell"], "capitalised prefix still suggests");

// Mirror of the ring cap: the compositor queue is 64 commands and drops
// on overflow. 20 letters is 40 KEY events plus one TEXT.
const WORD_CAP = 20;
function track(chars) {
  let word = "";
  let overflow = 0;
  for (const ch of chars) {
    if (overflow > 0 || word.length >= WORD_CAP)
      overflow++;
    else
      word += ch;
  }
  return { word, overflow, suggest: overflow === 0 && word.length >= 2 && word.length <= WORD_CAP };
}
eq(track("hel"), { word: "hel", overflow: 0, suggest: true }, "short word still suggests");
eq(track("a".repeat(20)), { word: "a".repeat(20), overflow: 0, suggest: true }, "cap still suggests");
eq(track("a".repeat(21)), { word: "a".repeat(20), overflow: 1, suggest: false }, "past the cap the strip hides");

// Mirror of Osk.qml's focus fingerprint: a word stamped in one input
// context must not commit in another (window/workspace/title switch).
function fingerprint(ctx) {
  return `${ctx.address}|${ctx.class}|${ctx.title}|${ctx.ws}`;
}
function contextMatches(stamped, current) {
  return stamped !== "" && current !== "" && stamped === current;
}
const term = fingerprint({ address: "0x1", class: "ghostty", title: "shell", ws: "1" });
const browser = fingerprint({ address: "0x2", class: "firefox", title: "Example", ws: "2" });
eq(contextMatches(term, term), true, "same context commits");
eq(contextMatches(term, browser), false, "window switch refuses");
eq(contextMatches("", term), false, "unstamped word refuses");
eq(contextMatches(term, ""), false, "unresolvable focus refuses");
eq(contextMatches(term, fingerprint({ address: "0x1", class: "ghostty", title: "shell — vim", ws: "1" })), false, "title drift refuses (loses a suggestion, deletes nothing)");

const t0 = Date.now();
for (let i = 0; i < 200; i++)
  ctx.suggest("qu" + "a".repeat(i % 5), 3);
const ms = Date.now() - t0;
if (ms > 2000) {
  console.error(`FAIL suggest too slow: ${ms}ms for 200 calls`);
  process.exit(1);
}

console.log(`predict tests passed (${ctx.wordCount()} words, 200 suggests in ${ms}ms)`);

// Generated wordfreq lists (da/de/es/fr/it/nl/pt/sv/nb/fi/pl): same API,
// frequency order preserved, case-insensitive prefixes incl. accents.
function loadLang(lang) {
  const c = {};
  vm.createContext(c);
  vm.runInContext(
    fs.readFileSync(path.join(__dirname, "..", "shell", "ekollof.osk", `Predict.${lang}.js`), "utf8"),
    c
  );
  return c;
}
const da = loadLang("da");
if (!(da.wordCount() > 20000)) {
  console.error(`FAIL da wordCount too small: ${da.wordCount()}`);
  process.exit(1);
}
eq(da.suggest("og", 3)[0], "og", "da top completion");
eq(da.suggest("OG", 3)[0], "og", "da case-insensitive");
if (da.suggest("æb", 3).length === 0) {
  console.error("FAIL da æ-prefix suggests nothing");
  process.exit(1);
}
const de = loadLang("de");
eq(de.suggest("un", 3)[0], "und", "de top completion");
eq(de.has("und"), true, "de has(und)");
if (de.suggest("straße", 3).length === 0 && de.suggest("str", 3).length === 0) {
  console.error("FAIL de str-prefix suggests nothing");
  process.exit(1);
}
console.log(`predict lang tests passed (da ${da.wordCount()} words, de ${de.wordCount()} words)`);

const map = {};
vm.createContext(map);
vm.runInContext(
  fs.readFileSync(path.join(__dirname, "..", "shell", "ekollof.osk", "PredictMap.js"), "utf8"),
  map
);
eq(map.fileFor("us"), "predict/en.qml", "us → english");
eq(map.fileFor("dk"), "predict/da.qml", "dk → danish");
eq(map.fileFor("ca"), "predict/fr.qml", "ca default is French (Canada)");
eq(map.fileFor("ca(eng)"), "predict/en.qml", "ca(eng) is English");
eq(map.fileFor("ca(ike)"), "", "Inuktitut gets no strip");
eq(map.fileFor("ch"), "predict/de.qml", "ch default is German");
eq(map.fileFor("ch(fr)"), "predict/fr.qml", "Swiss French");
eq(map.fileFor("ch(fr_mac)"), "predict/fr.qml", "Swiss French mac");
eq(map.fileFor("de(pl)"), "predict/pl.qml", "Polish on a German layout");
eq(map.fileFor("de(tr)"), "", "Turkish gets no strip");
eq(map.fileFor("de(ro)"), "", "Romanian variant gets no strip");
eq(map.fileFor("lu"), "", "no xkb layout lu");
eq(map.fileFor("ru"), "", "no dictionary");
eq(map.fileFor("gb(pl)"), "predict/pl.qml", "Polish on a UK layout");
eq(map.fileFor("se(rus)"), "", "Russian variant gets no strip");
eq(map.fileFor(""), "", "empty layout");
console.log("predict layout map passed");
