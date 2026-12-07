'use strict';
// Reads "claude -p --output-format stream-json" from stdin and prints the read-only connector
// tools the morning report may use, comma separated. Exits 1 if a required one is missing.
const fs = require('fs');

const REQUIRED = [
  [/gmail/i, 'search_threads'],
  [/gmail/i, 'get_thread'],
  [/calendar/i, 'list_events'],
  [/todoist/i, 'find-tasks-by-date'],
];
const OPTIONAL = [
  [/calendar/i, 'get_event'],
  [/todoist/i, 'find-tasks'],
];

const parse = (line) => { try { return JSON.parse(line); } catch { return null; } };
const init = fs.readFileSync(0, 'utf8').split('\n').map(parse)
  .find((event) => event?.type === 'system' && event.subtype === 'init');
if (!init) {
  console.error('Claude did not report its tools.');
  process.exit(1);
}

const tools = init.tools ?? [];
const find = ([server, name]) => tools.find((tool) => {
  const parts = tool.split('__');
  return parts.length === 3 && parts[0] === 'mcp' && server.test(parts[1]) && parts[2] === name;
});

const missing = REQUIRED.filter((wanted) => !find(wanted));
if (missing.length) {
  console.error(`Missing: ${missing.map(([server, name]) => `${server.source} ${name}`).join(', ')}`);
  console.error(`Connectors: ${JSON.stringify(init.mcp_servers ?? [])}`);
  console.error(`Connector tools seen:\n${tools.filter((t) => t.startsWith('mcp__')).join('\n') || '(none)'}`);
  process.exit(1);
}
console.log([...REQUIRED, ...OPTIONAL].map(find).filter(Boolean).join(','));
