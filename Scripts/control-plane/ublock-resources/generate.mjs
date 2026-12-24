// generate.mjs <uBlock source folder> <output.json>
//
// Builds the resources Ohm's content filter loads for scriptlets (`##+js(...)`)
// and `$redirect` filters from a uBlock Origin source release, in adblock-rust's
// resource format: each scriptlet and each function it depends on, as source, and
// each redirect resource, as data. uBlock Origin's resources are GPL-3.0; Ohm
// fetches the generated file at runtime as data and never compiles it in.
// Scriptlets uBlock runs only for trusted lists carry the permission only
// Ohm's own lists hold. The engine answers a page's scriptlets as one script,
// which Ohm runs in the page's own world and again in a world of its own, so
// each scriptlet says which one it runs in and does nothing in the other: the
// `scriptletWorld` the core declares around the script. Ohm's own scriptlets,
// in `ohm-scriptlets.mjs`, go in beside uBlock's.
import { readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { join, extname } from 'node:path';
import { pathToFileURL } from 'node:url';
import { ohmScriptlets } from './ohm-scriptlets.mjs';

const [source, output] = process.argv.slice(2);
if (!source || !output) {
  console.error('usage: generate.mjs <uBlock source folder> <output.json>');
  process.exit(64);
}
const base64 = (text) => Buffer.from(text).toString('base64');
const { builtinScriptlets } = await import(pathToFileURL(join(source, 'src/js/resources/scriptlets.js')).href);
const resources = [];
const names = new Set();
// A scriptlet uBlock runs only for trusted lists needs adblock-rust's
// permission bit 1, which only the lists Ohm itself chooses carry.
const trusted = 1;
// The scriptlet's source inside a function of the same name, which the engine
// reads to call it. `FilterLibrary` looks for the check to tell whether a
// world has anything to run.
const inItsWorld = ({ name, fn, world }) => {
  const source = fn.toString();
  const called = /^function\s+([\w$]+)\s*\(/.exec(source)?.[1];
  if (!called) throw new Error(`${name} is not a named function.`);
  return `function ${called}(...args) {
if (scriptletWorld !== '${world === 'ISOLATED' ? 'isolated' : 'page'}') { return; }
return (${source})(...args);
}`;
};
for (const scriptlet of [...builtinScriptlets, ...ohmScriptlets]) {
  if (names.has(scriptlet.name)) continue;
  names.add(scriptlet.name);
  resources.push({
    name: scriptlet.name,
    aliases: scriptlet.aliases ?? [],
    kind: { mime: scriptlet.name.endsWith('.fn') ? 'fn/javascript' : 'application/javascript' },
    content: base64(scriptlet.name.endsWith('.fn') ? scriptlet.fn.toString() : inItsWorld(scriptlet)),
    dependencies: scriptlet.dependencies ?? [],
    ...(scriptlet.requiresTrust ? { permission: trusted } : {}),
  });
}
// Redirect resources: uBlock's map names each file in web_accessible_resources
// and its aliases.
const mimes = { '.js': 'application/javascript', '.gif': 'image/gif', '.png': 'image/png', '.html': 'text/html',
  '.txt': 'text/plain', '.json': 'application/json', '.mp3': 'audio/mp3', '.mp4': 'video/mp4', '.css': 'text/css', '.xml': 'text/xml' };
const { default: redirects } = await import(pathToFileURL(join(source, 'src/js/redirect-resources.js')).href);
const files = new Set(readdirSync(join(source, 'src/web_accessible_resources')));
for (const [name, details] of redirects) {
  const file = name;
  if (!files.has(file) || names.has(name)) continue;
  const mime = mimes[extname(file)];
  if (!mime) continue;
  const bytes = readFileSync(join(source, 'src/web_accessible_resources', file));
  names.add(name);
  resources.push({ name, aliases: details?.alias ? [].concat(details.alias) : [], kind: { mime },
    content: bytes.toString('base64'), dependencies: [] });
}
resources.sort((a, b) => a.name.localeCompare(b.name));
writeFileSync(output, JSON.stringify(resources) + '\n');
console.log(JSON.stringify({ resources: resources.length,
  scriptlets: resources.filter((r) => r.kind.mime === 'application/javascript' && r.name.endsWith('.js') && !files.has(r.name)).length,
  functions: resources.filter((r) => r.kind.mime === 'fn/javascript').length,
  redirects: resources.filter((r) => files.has(r.name)).length, trusted: resources.filter((r) => r.permission).length,
  isolated: builtinScriptlets.filter((s) => s.world === 'ISOLATED').length }));
