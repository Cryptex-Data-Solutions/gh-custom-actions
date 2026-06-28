// better-add-to-project — drop-in replacement for actions/add-to-project, but idempotent.
//
// Same inputs as the official action (project-url, github-token, labeled, label-operator)
// and the same `itemId` output. The difference: addProjectV2ItemById returns the EXISTING
// item when the content is already on the board, so this never errors on a duplicate.
// Run it on every event — no `if` guard, no concurrency group.
//
// Env (action.yml + runner): GH_TOKEN, PROJECT_URL, LABELED, LABEL_OPERATOR, CONTENT_ID,
//   GITHUB_EVENT_PATH, GITHUB_OUTPUT
// Output: itemId (the project item node id), written to $GITHUB_OUTPUT.

import fs from 'node:fs';

const { GH_TOKEN, PROJECT_URL, LABELED = '', LABEL_OPERATOR = 'OR', CONTENT_ID, GITHUB_EVENT_PATH, GITHUB_OUTPUT } = process.env;
for (const [k, v] of Object.entries({ GH_TOKEN, PROJECT_URL })) {
  if (!v) { console.error(`Missing required input: ${k}`); process.exit(1); }
}

async function gql(query, variables) {
  const res = await fetch('https://api.github.com/graphql', {
    method: 'POST',
    headers: { Authorization: `bearer ${GH_TOKEN}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ query, variables }),
  });
  const json = await res.json();
  if (json.errors) throw new Error(JSON.stringify(json.errors));
  return json.data;
}

// https://github.com/orgs/ORG/projects/N  or  /users/USER/projects/N
function parseProjectUrl(u) {
  const m = u.match(/github\.com\/(orgs|users)\/([^/]+)\/projects\/(\d+)/);
  if (!m) throw new Error(`Bad project-url: ${u}`);
  return { kind: m[1] === 'orgs' ? 'organization' : 'user', login: m[2], number: Number(m[3]) };
}

// the issue/PR (node id + labels) from the triggering event
function eventItem() {
  if (!GITHUB_EVENT_PATH || !fs.existsSync(GITHUB_EVENT_PATH)) return null;
  const e = JSON.parse(fs.readFileSync(GITHUB_EVENT_PATH, 'utf8'));
  const it = e.issue || e.pull_request;
  if (!it) return null;
  return { nodeId: it.node_id, labels: (it.labels || []).map(l => (typeof l === 'string' ? l : l.name)) };
}

// same semantics as actions/add-to-project: OR = has any, AND = has all, NOT = has none
function passesLabelFilter(labels) {
  const want = LABELED.split(',').map(s => s.trim()).filter(Boolean).map(s => s.toLowerCase());
  if (!want.length) return true;
  const have = new Set(labels.map(l => l.toLowerCase()));
  const op = LABEL_OPERATOR.toUpperCase();
  if (op === 'AND') return want.every(l => have.has(l));
  if (op === 'NOT') return !want.some(l => have.has(l));
  return want.some(l => have.has(l)); // OR (default)
}

const { kind, login, number } = parseProjectUrl(PROJECT_URL);

const ev = eventItem();
const contentId = CONTENT_ID || ev?.nodeId;
if (!contentId) { console.log('No issue/PR to add — nothing to do.'); process.exit(0); }

if (!passesLabelFilter(ev ? ev.labels : [])) {
  console.log(`Label filter (${LABEL_OPERATOR} of [${LABELED}]) not matched — skipping.`);
  process.exit(0);
}

const projData = await gql(`
  query($login:String!,$number:Int!){ ${kind}(login:$login){ projectV2(number:$number){ id } } }`,
  { login, number });
const projectId = projData[kind]?.projectV2?.id;
if (!projectId) throw new Error(`Project #${number} not found for ${login}`);

async function addItem() {
  const d = await gql(`
    mutation($p:ID!,$c:ID!){ addProjectV2ItemById(input:{projectId:$p,contentId:$c}){ item{ id } } }`,
    { p: projectId, c: contentId });
  return d.addProjectV2ItemById.item.id;
}

// belt-and-braces: if the mutation ever errors, an already-present item still counts as success
async function findItem() {
  const d = await gql(`
    query($id:ID!){ node(id:$id){
      ... on Issue { projectItems(first:50){ nodes{ id project{ id } } } }
      ... on PullRequest { projectItems(first:50){ nodes{ id project{ id } } } }
    } }`, { id: contentId });
  return (d.node?.projectItems?.nodes || []).find(n => n.project.id === projectId)?.id || null;
}

let itemId;
try {
  itemId = await addItem();          // returns the existing item if already added — idempotent
} catch (e) {
  itemId = await findItem();
  if (!itemId) throw e;
}

console.log(`On board: item ${itemId}`);
if (GITHUB_OUTPUT) fs.appendFileSync(GITHUB_OUTPUT, `itemId=${itemId}\n`);
