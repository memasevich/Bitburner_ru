import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const errors = [];
const warnings = [];
const fail = (message) => errors.push(message);
const warn = (message) => warnings.push(message);
const rel = (file) => path.join(root, file);
const read = (file) => fs.readFileSync(rel(file), "utf8");

// 1. Parse every product JavaScript file. This catches syntax errors without
// executing game/Electron code.
const jsFiles = [
  "translation/resources/app/dist/ru-translation.js",
  "translation/resources/app/dist/ru-documentation.js",
  "translation/resources/app/updater.js",
  "translation/resources/app/main.js",
  "translation/resources/app/menu.js",
  "translation/resources/app/utils.js",
  "website/learn-js-ru/app.js",
  "website/learn-js-ru/lessons.js",
];
for (const file of jsFiles) {
  try {
    new vm.Script(read(file), { filename: file });
  } catch (error) {
    fail(`Syntax error in ${file}: ${error.message}`);
  }
}

// 2. Translation dictionary checks.
let translations = {};
let translationLiteral = "";
try {
  const source = read("translation/resources/app/dist/ru-translation.js");
  const start = source.indexOf("const translations = Object.freeze(");
  const end = source.indexOf("const protectedSelector");
  if (start < 0 || end < 0) throw new Error("translation markers not found");
  translationLiteral = source
    .slice(start + "const translations = Object.freeze(".length, end)
    .replace(/\s*\);\s*$/, "");
  translations = vm.runInNewContext("(" + translationLiteral + ")");
  if (!translations || typeof translations !== "object") throw new Error("translations is not an object");
} catch (error) {
  fail(`Cannot read translation dictionary: ${error.message}`);
}

const placeholderPattern = /\{\d+\}|%[sdif]|\$\{[^}]+\}|\$\d+/g;
let placeholderMismatches = 0;
for (const [source, target] of Object.entries(translations)) {
  if (typeof target !== "string") {
    fail(`Translation value is not a string: ${JSON.stringify(source)}`);
    continue;
  }
  const sourceTokens = (source.match(placeholderPattern) || []).sort().join(",");
  const targetTokens = (target.match(placeholderPattern) || []).sort().join(",");
  if (sourceTokens !== targetTokens) {
    placeholderMismatches++;
    if (placeholderMismatches <= 10) {
      fail(`Placeholder mismatch: ${JSON.stringify(source)} -> ${JSON.stringify(target)}`);
    }
  }
}
if (placeholderMismatches > 10) fail(`Placeholder mismatches: ${placeholderMismatches} total`);

const duplicateKeyPattern = /^ {4}(?:"((?:[^"\\]|\\.)*)"|([A-Za-z_$][\w$]*))\s*:/gm;
const keyCounts = new Map();
let keyMatch;
while ((keyMatch = duplicateKeyPattern.exec(translationLiteral))) {
  const key = keyMatch[1] !== undefined ? keyMatch[1] : keyMatch[2];
  keyCounts.set(key, (keyCounts.get(key) || 0) + 1);
}
const duplicatedKeys = [...keyCounts.entries()].filter(([, count]) => count > 1);
if (duplicatedKeys.length) {
  warn(`Duplicate translation keys: ${duplicatedKeys.length}. JavaScript keeps the last value; consider deduplicating.`);
}

// 3. Version consistency.
let manifestVersion = null;
try {
  manifestVersion = JSON.parse(read("translation/resources/app/dist/version.json")).version;
} catch (error) {
  fail(`Cannot read version.json: ${error.message}`);
}
const runtimeVersion = /window\.BitburnerRussianTranslation\s*=\s*\{\s*version:\s*"([^"]+)"/.exec(
  read("translation/resources/app/dist/ru-translation.js"),
);
if (!runtimeVersion) {
  fail("Runtime version marker not found in ru-translation.js");
} else if (manifestVersion && runtimeVersion[1] !== manifestVersion) {
  fail(`Runtime version ${runtimeVersion[1]} does not match version.json ${manifestVersion}`);
}

// 4. Documentation page map: every file referenced by the pages array must
// exist in docs-ru.
try {
  const docsSource = read("translation/resources/app/dist/ru-documentation.js");
  const pageFiles = [...docsSource.matchAll(/\{\s*file:\s*"([^"]+)",\s*key:/g)].map((match) => match[1]);
  if (pageFiles.length === 0) fail("No documentation pages found in ru-documentation.js");
  for (const file of pageFiles) {
    if (!fs.existsSync(rel(path.join("translation/resources/app/dist/docs-ru", file)))) {
      fail(`Documentation file is missing: ${file}`);
    }
  }
  if (!docsSource.includes("isNewerChangelog") || !docsSource.includes("en/changelog.md")) {
    warn("Changelog freshness guard not found in ru-documentation.js");
  }
} catch (error) {
  fail(`Cannot read documentation bundle: ${error.message}`);
}

// 5. Course checks: unique ids, notes, executable samples, HTML balance.
try {
  const context = { window: {} };
  vm.createContext(context);
  vm.runInContext(read("website/learn-js-ru/lessons.js"), context, { filename: "lessons.js" });
  const lessons = context.window.COURSE_LESSONS;
  const notes = context.window.COURSE_BITBURNER_NOTES || {};
  if (!Array.isArray(lessons) || lessons.length === 0) {
    fail("COURSE_LESSONS is missing or empty");
  } else {
    const ids = new Set();
    const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;
    for (const lesson of lessons) {
      if (!lesson.id || !lesson.title || !lesson.code || !lesson.body) {
        fail(`Lesson has missing fields: ${JSON.stringify(lesson.id)}`);
        continue;
      }
      if (ids.has(lesson.id)) fail(`Duplicate lesson id: ${lesson.id}`);
      ids.add(lesson.id);
      if (!notes[lesson.id]) fail(`Lesson has no Bitburner note: ${lesson.id}`);
      try {
        new AsyncFunction("console", '"use strict";\n' + lesson.code);
      } catch (error) {
        fail(`Lesson code does not parse (${lesson.id}): ${error.message}`);
      }
      const stack = [];
      const voidTags = new Set(["br", "hr", "img", "input", "meta", "link"]);
      const tagPattern = /<(\/?)([a-z][a-z0-9]*)\b([^>]*)>/gi;
      let tag;
      while ((tag = tagPattern.exec(lesson.body))) {
        const [, closing, rawName] = tag;
        const name = rawName.toLowerCase();
        if (voidTags.has(name)) continue;
        if (!closing) {
          stack.push(name);
          continue;
        }
        if (stack[stack.length - 1] === name) {
          stack.pop();
          continue;
        }
        fail(`Lesson HTML has a stray closing </${name}>: ${lesson.id}`);
        const index = stack.lastIndexOf(name);
        if (index >= 0) stack.length = index;
      }
      if (stack.length) fail(`Lesson HTML has unclosed tags (${lesson.id}): ${stack.join(", ")}`);
      if (/<\/[a-z][a-z0-9]*\s+[^>]*>/i.test(lesson.body)) {
        fail(`Lesson HTML has an end tag with attributes: ${lesson.id}`);
      }
    }
    for (const noteId of Object.keys(notes)) {
      if (!ids.has(noteId)) fail(`Bitburner note has no matching lesson: ${noteId}`);
    }
  }
} catch (error) {
  fail(`Cannot read course lessons: ${error.message}`);
}

// 6. Installer safety markers. These are regression guards for the dangerous
// backup/uninstall paths.
const installer = read("translation/install-ru.ps1");
for (const marker of ["Get-FileHash", "Set-UiReplacements", "Could not save to Steam Cloud", "-Force"]) {
  if (!installer.includes(marker)) fail(`install-ru.ps1 is missing safety marker: ${marker}`);
}
const uninstaller = read("translation/uninstall-ru.ps1");
for (const marker of ["Get-FileHash", ".ru-backup", "Test-Path $AsarPath", "-Force"]) {
  if (!uninstaller.includes(marker)) fail(`uninstall-ru.ps1 is missing safety marker: ${marker}`);
}

// 7. Report.
for (const message of warnings) console.log("[WARN]", message);
if (errors.length) {
  for (const message of errors) console.error("[ERR] ", message);
  console.error(`Validation failed: ${errors.length} error(s), ${warnings.length} warning(s).`);
  process.exit(1);
}
console.log(
  `Validation passed: ${Object.keys(translations).length} translations, ${duplicatedKeys.length} duplicate key warning(s), ${warnings.length} warning(s).`,
);
