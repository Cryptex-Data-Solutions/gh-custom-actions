// project-field-sync — set a Projects v2 single-select field from a label prefix.
// Generic: label "client:anupa-ramnarain" + field "Client" -> Client = "Anupa Ramnarain".
//
// Modes (SYNC_MODE):
//   event     - sync the single issue from the triggering event payload
//               (use on  issues: [opened, labeled, unlabeled])
//   reconcile - sweep every item on the project (use on a cron — drift repair)
//
// Env (set by action.yml + the runner):
//   GH_TOKEN, PROJECT_URL, LABEL_PREFIX, FIELD_NAME, SYNC_MODE, GITHUB_EVENT_PATH
//
// Matching: the label suffix is matched to a field option by normalising both
// (lowercase, strip non-alphanumerics) — "anupa-ramnarain" == "Anupa Ramnarain",
// "kpmed-core" == "Kpmed/Core". A label with no matching option is left alone.

import fs from 'node:fs';

const { GH_TOKEN, PROJECT_URL, LABEL_PREFIX, FIELD_NAME, SYNC_MODE = 'event', GITHUB_EVENT_PATH } = process.env;
for (const [k, v] of Object.entries({ GH_TOKEN, PROJECT_URL, LABEL_PREFIX, FIELD_NAME })) {
  if (!v) { console.error(`Missing required input: ${k}`); process.exit(1); }
}

const norm = s => s.toLowerCase().replace(/[^a-z0-9]/g, '');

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

// https://github.com/orgs/ORG/projects/6  or  /users/USER/projects/6
function parseProjectUrl(u) {
  const m = u.match(/github\.com\/(orgs|users)\/([^/]+)\/projects\/(\d+)/);
  if (!m) throw new Error(`Bad project-url: ${u}`);
  return { kind: m[1] === 'orgs' ? 'organization' : 'user', login: m[2], number: Number(m[3]) };
}
const { kind, login, number } = parseProjectUrl(PROJECT_URL);

async function loadProject() {
  const data = await gql(`
    query($login:String!,$number:Int!,$field:String!){
      ${kind}(login:$login){ projectV2(number:$number){
        id
        field(name:$field){ ... on ProjectV2SingleSelectField { id options { id name } } }
      } }
    }`, { login, number, field: FIELD_NAME });
  const p = data[kind]?.projectV2;
  if (!p) throw new Error(`Project #${number} not found for ${login}`);
  if (!p.field) throw new Error(`Single-select field "${FIELD_NAME}" not found on the project`);
  return { projectId: p.id, field: p.field };
}

// null = no prefix label (clear); undefined = label present but no matching option (skip); else option id
function desiredOption(labelNames, field) {
  const lp = LABEL_PREFIX.toLowerCase();
  const matches = labelNames.filter(n => n.toLowerCase().startsWith(lp));
  if (!matches.length) return null;
  if (matches.length > 1) console.warn(`! multiple "${LABEL_PREFIX}" labels: ${matches.join(', ')} — using first`);
  const suffix = matches[0].slice(LABEL_PREFIX.length);
  const opt = field.options.find(o => norm(o.name) === norm(suffix));
  if (!opt) { console.warn(`! no "${FIELD_NAME}" option matches label "${matches[0]}"`); return undefined; }
  return opt.id;
}

async function findItem(contentNodeId, projectId) {
  const data = await gql(`
    query($id:ID!){ node(id:$id){ ... on Issue { projectItems(first:50){ nodes{ id project{ id } } } } } }`,
    { id: contentNodeId });
  const found = (data.node?.projectItems?.nodes || []).find(n => n.project.id === projectId);
  return found ? found.id : null;
}

async function addItem(projectId, contentNodeId) {
  const data = await gql(`
    mutation($p:ID!,$c:ID!){ addProjectV2ItemById(input:{projectId:$p,contentId:$c}){ item{ id } } }`,
    { p: projectId, c: contentNodeId });
  return data.addProjectV2ItemById.item.id;
}

async function applyField(projectId, itemId, fieldId, optionId) {
  if (optionId) {
    await gql(`mutation($p:ID!,$i:ID!,$f:ID!,$o:String!){
      updateProjectV2ItemFieldValue(input:{projectId:$p,itemId:$i,fieldId:$f,value:{singleSelectOptionId:$o}}){ projectV2Item{ id } } }`,
      { p: projectId, i: itemId, f: fieldId, o: optionId });
  } else {
    await gql(`mutation($p:ID!,$i:ID!,$f:ID!){
      clearProjectV2ItemFieldValue(input:{projectId:$p,itemId:$i,fieldId:$f}){ projectV2Item{ id } } }`,
      { p: projectId, i: itemId, f: fieldId });
  }
}

async function runEvent({ projectId, field }) {
  if (!GITHUB_EVENT_PATH || !fs.existsSync(GITHUB_EVENT_PATH)) { console.log('No event payload — skipping.'); return; }
  const issue = JSON.parse(fs.readFileSync(GITHUB_EVENT_PATH, 'utf8')).issue;
  if (!issue) { console.log('Event has no issue — nothing to do.'); return; }

  const optionId = desiredOption((issue.labels || []).map(l => l.name), field);
  if (optionId === undefined) return;                       // label present but no option — leave as-is

  let itemId = await findItem(issue.node_id, projectId);
  if (!itemId) {
    if (!optionId) { console.log(`#${issue.number}: no ${FIELD_NAME} label and not on project — skipping`); return; }
    itemId = await addItem(projectId, issue.node_id);
  }
  await applyField(projectId, itemId, field.id, optionId);
  console.log(`#${issue.number}: ${FIELD_NAME} ${optionId ? 'set' : 'cleared'}`);
}

async function runReconcile({ projectId, field }) {
  let cursor = null, set = 0, cleared = 0, seen = 0;
  do {
    const data = await gql(`
      query($login:String!,$number:Int!,$cursor:String,$field:String!){
        ${kind}(login:$login){ projectV2(number:$number){ items(first:50, after:$cursor){
          pageInfo{ hasNextPage endCursor }
          nodes{
            id
            current: fieldValueByName(name:$field){ ... on ProjectV2ItemFieldSingleSelectValue { optionId } }
            content{ ... on Issue { labels(first:30){ nodes{ name } } } }
          }
        } } }
      }`, { login, number, cursor, field: FIELD_NAME });
    const conn = data[kind].projectV2.items;
    for (const it of conn.nodes) {
      if (!it.content?.labels) continue;                    // PRs/drafts
      seen++;
      const want = desiredOption(it.content.labels.nodes.map(l => l.name), field);
      if (want === undefined) continue;
      const cur = it.current ? it.current.optionId : null;
      if ((want || null) === (cur || null)) continue;       // already correct
      await applyField(projectId, it.id, field.id, want);
      want ? set++ : cleared++;
    }
    cursor = conn.pageInfo.hasNextPage ? conn.pageInfo.endCursor : null;
  } while (cursor);
  console.log(`Reconcile: ${seen} items, set=${set} cleared=${cleared}`);
}

const project = await loadProject();
if (SYNC_MODE === 'reconcile') await runReconcile(project);
else await runEvent(project);
