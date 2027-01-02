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
eq(ctx.has("xyzq"), false, "has(xyzq)");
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
function commitText(currentWord, word) {
  if (currentWord.length > 0 && /^\p{Lu}/u.test(currentWord))
    return word[0].toUpperCase() + word.slice(1);
  return word;
}
eq(commitText("Hel", "hello"), "Hello", "typed capital carries to commit");
eq(commitText("hel", "hello"), "hello", "lowercase commit stays lowercase");
eq(stripSuggestions("Hel"), ["help", "hello", "hell"], "capitalised prefix still suggests");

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
console.log(`predict lang tests passed (da ${da.wordCount()} words, de ${de.wordCount()} words)`);
