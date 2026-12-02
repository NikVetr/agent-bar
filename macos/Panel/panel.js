'use strict';
const $ = (id) => document.getElementById(id);
const body = $('content'),
    tabs = document.querySelector('nav');
const search = /** @type {HTMLInputElement} */ ($('search'));
const scope = /** @type {HTMLSelectElement} */ ($('scope'));
const rpc = (...args) => window.webkit.messageHandlers.agentBar.postMessage(args.map(String));
const cli = (...args) => rpc('cli', ...args);
let tab = 'Chats',
    snapshot = {},
    settings = {},
    revision = 0,
    timer,
    stateFilter = '',
    activeQuery = '',
    busy = 0;
const cache = new Map();
function node(tag, text, cls) {
    const e = document.createElement(tag);
    if (text != null) e.textContent = String(text);
    if (cls) e.className = cls;
    return e;
}
function notice(text = '') {
    $('notice').textContent = text;
    $('notice').hidden = !text;
}
function button(label, fn) {
    const b = node('button', label);
    b.type = 'button';
    b.onclick = async () => {
        b.disabled = true;
        busy++;
        try {
            await fn();
        } catch (e) {
            notice(String(e.message || e));
        } finally {
            busy--;
            b.disabled = false;
        }
    };
    return b;
}
function row(parent, title, meta = '') {
    const article = node('article');
    article.append(node('div', title, 'title'));
    if (meta) article.append(node('div', meta, 'meta'));
    const actions = node('div', null, 'actions');
    article.append(actions);
    parent.append(article);
    return actions;
}
function section(parent, title) {
    const el = node('section');
    el.append(node('h2', title));
    parent.append(el);
    return el;
}
function empty(parent, msg) {
    parent.append(node('p', msg, 'empty'));
}
function group(parent, title) {
    const d = node('details');
    d.append(node('summary', title));
    parent.append(d);
    return d;
}
function fmtDate(s) {
    return s ? new Date(s * 1000).toLocaleString(undefined, { dateStyle: 'short', timeStyle: 'short' }) : '';
}
function textMatch(...values) {
    return values.some((v) =>
        String(v ?? '')
            .toLowerCase()
            .includes(activeQuery.toLowerCase()),
    );
}
function options(el, entries, previous) {
    el.replaceChildren(...entries.map(([value, label]) => new Option(label, value)));
    if (entries.some(([k]) => k === previous)) el.value = previous;
}
function select(label, entries, old, fn) {
    const el = node('select');
    el.setAttribute('aria-label', label);
    options(el, entries, old);
    el.onchange = () => fn?.(el.value);
    return el;
}
function action(el, label, ...args) {
    el.append(
        button(label, async () => {
            const result = await cli(...args);
            notice(result?.path || result?.message || label + ' completed');
            if (!['focus', 'resume', 'transcript', 'show-scm'].includes(args[0])) await load();
        }),
    );
}
function copy(el, text) {
    el.append(
        button('Copy', async () => {
            await rpc('copy', text);
            notice('Copied');
        }),
    );
}
function openChat(el, r) {
    if (['tab', 'codex-editor', 'codex-sidebar'].includes(r.target?.kind))
        action(el, 'Open', 'focus', r.key, r.window, snapshot.cutoff);
}
function marked(el, parts) {
    parts.forEach((s, i) => el.append(i % 2 ? node('mark', s) : document.createTextNode(s)));
}
async function cached(name, get) {
    if (!cache.has(name))
        cache.set(
            name,
            get().catch((e) => {
                cache.delete(name);
                throw e;
            }),
        );
    return cache.get(name);
}
function tabsFor(s) {
    return [
        'Chats',
        ...(s.queues ? ['Queues'] : []),
        ...(s.cluster ? ['Cluster'] : []),
        'Git',
        'Messages',
        'Tickets',
        'History',
        'Quota',
        'Info',
    ];
}
async function showTab(name) {
    if (name === 'working' || name === 'waiting') {
        stateFilter = name;
        name = 'Chats';
    } else stateFilter = '';
    tab = name;
    search.value = '';
    scope.replaceChildren();
    body.replaceChildren();
    notice();
    await load();
}
window.showTab = showTab;
window.refreshPanel = async () => {
    if (
        busy ||
        search.value ||
        tab === 'Settings' ||
        tab === 'Info' ||
        tab === 'History' ||
        body.querySelector('details[open]') ||
        body.contains(document.activeElement) ||
        document.activeElement === scope
    )
        return;
    const offset = body.scrollTop;
    cache.delete('checklists');
    await load();
    body.scrollTop = offset;
};
async function load() {
    const token = ++revision,
        current = tab,
        query = search.value.trim();
    try {
        const [snap, prefs] = await Promise.all([
            rpc('read', 'snapshot').catch((error) => ({ rows: [], windows: [], error: String(error) })),
            rpc('read', 'settings'),
        ]);
        if (token !== revision) return;
        snapshot = snap;
        settings = prefs;
        activeQuery = query;
        $('summary').textContent = snap.error
            ? 'Collector unavailable'
            : Date.now() / 1000 - snap.updated > 25
              ? 'Collector stopped updating'
              : (snap.counts?.review ?? 0) +
                ' need review · ' +
                (snap.counts?.working ?? 0) +
                ' working · ' +
                (snap.counts?.waiting ?? 0) +
                ' waiting';
        tabs.replaceChildren(
            ...tabsFor(prefs).map((name) => {
                const b = button(name, () => showTab(name));
                b.setAttribute('aria-current', String(name === current));
                return b;
            }),
        );
        if (!tabsFor(prefs).includes(current) && current !== 'Settings' && current !== 'Windows')
            return showTab('Settings');
        $('filters').hidden = current === 'Settings';
        $('filters').style.display = current === 'Settings' ? 'none' : 'flex';
        const container = document.createDocumentFragment();
        let entries = [];
        if (current === 'Chats')
            entries = [
                ['', 'All chats'],
                ['review', 'Needs review'],
                ['working', 'Working'],
                ['waiting', 'Waiting'],
            ];
        if (current === 'Info')
            entries = [
                ['', 'User configuration'],
                ...Array.from(new Set((snap.windows || []).flatMap((w) => w.roots || []))).map((p) => [p, p]),
            ];
        if (current === 'History') {
            let history = await cached('history', async () => {
                let data = await rpc('read', 'history');
                if (!Array.isArray(data)) {
                    await cli('inventory');
                    data = await rpc('read', 'history');
                }
                return data;
            });
            if (token !== revision) return;
            entries = [
                ['', 'All projects'],
                ...Array.from(new Set(history.map((r) => r.folder)))
                    .sort()
                    .map((p) => [p, p]),
            ];
        }
        options(scope, entries, stateFilter || scope.value);
        stateFilter = '';
        scope.hidden = !entries.length;
        search.placeholder =
            current === 'History' || current === 'Chats'
                ? 'Search titles and messages…'
                : 'Search ' + current.toLowerCase() + '…';
        await views[current](container, snap);
        if (token !== revision) return;
        body.replaceChildren(container);
        if (!body.children.length) empty(body, query ? 'No matches.' : 'Nothing to show yet.');
    } catch (e) {
        if (token === revision) {
            notice(String(e.message || e));
            body.replaceChildren();
        }
    }
}
function chatQuery() {
    const filters = {};
    const words = activeQuery
        .replace(
            /(?:^|\s)(?:filter:)?(repo|from|provider|after|before):(?:"([^"]*)"|(\S+))/g,
            (_, key, quoted, bare) => {
                filters[key] = quoted ?? bare;
                return ' ';
            },
        )
        .trim();
    return { words, filters };
}
function searchArgs(filters, keys) {
    return keys.flatMap((key) => (filters[key] ? ['--' + key, filters[key]] : []));
}
function dateLimit(value) {
    if (!value) return null;
    const ago = /^(\d+)([hdw])$/.exec(value);
    return ago
        ? Date.now() / 1000 - Number(ago[1]) * { h: 3600, d: 86400, w: 604800 }[ago[2]]
        : Date.parse(value + 'T00:00:00') / 1000;
}
function matchesChat(r, hit) {
    const { words, filters } = chatQuery();
    const folder = r.folder || r.roots?.[0] || r.project || '';
    if (
        filters.repo &&
        !folder.toLowerCase().split('/').includes(filters.repo.toLowerCase()) &&
        !folder.toLowerCase().startsWith(filters.repo.toLowerCase() + '/') &&
        folder.toLowerCase() !== filters.repo.toLowerCase()
    )
        return false;
    if (filters.provider && r.provider !== filters.provider) return false;
    if (hit) return true;
    const time = r.last || r.state_at || 0,
        since = dateLimit(filters.after),
        before = dateLimit(filters.before);
    if ((since != null && time < since) || (before != null && time >= before)) return false;
    return (
        !filters.from &&
        [r.title, r.project, folder, r.provider].some((v) =>
            String(v || '')
                .toLowerCase()
                .includes(words.toLowerCase()),
        )
    );
}
async function hits() {
    if (!activeQuery) return [];
    const { words, filters } = chatQuery();
    if (!words) return [];
    const args = [
        'search-history',
        words,
        ...searchArgs(filters, ['from', 'provider', 'after', 'before', 'repo']),
    ];
    if (tab === 'History' && scope.value && !filters.repo) args.push('--repo', scope.value);
    try {
        return (await cli(...args)).results || [];
    } catch (error) {
        if (tab === 'Chats' && String(error).includes('index not built')) {
            notice('Showing title matches. Refresh History to index messages.');
            return [];
        }
        throw error;
    }
}
function snippet(actions, hit) {
    const { words: query, filters } = chatQuery();
    const line = node('p', null, 'meta');
    marked(line, hit.parts || [hit.excerpt]);
    actions.before(line);
    let context;
    const navigate = async (message, occurrence) => {
        const args = [
            'search-history',
            query,
            '--conversation',
            hit.key,
            '--message',
            message,
            ...searchArgs(filters, ['from', 'after', 'before']),
        ];
        if (occurrence) args.push('--hit', occurrence);
        const c = (await cli(...args)).context;
        if (!context) {
            context = node('div');
            actions.after(context);
        }
        context.replaceChildren();
        if (c.before) context.append(node('p', c.before.role + ' · ' + c.before.text, 'meta'));
        const focus = node('p');
        marked(focus, c.parts);
        context.append(focus);
        if (c.after) context.append(node('p', c.after.role + ' · ' + c.after.text, 'meta'));
        context.append(
            node(
                'span',
                'Message ' + c.message + '/' + c.messages + ' · Match ' + c.hit + '/' + c.hits + ' ',
            ),
        );
        if (c.hit > 1 || c.message > 1)
            context.append(
                button('Previous', () =>
                    c.hit > 1 ? navigate(c.message, c.hit - 1) : navigate(c.message - 1, -1),
                ),
            );
        if (c.hit < c.hits || c.message < c.messages)
            context.append(
                button('Next', () =>
                    c.hit < c.hits ? navigate(c.message, c.hit + 1) : navigate(c.message + 1, 1),
                ),
            );
        action(
            context,
            'Open transcript',
            'transcript',
            hit.key,
            query,
            '--message',
            c.message,
            '--hit',
            c.hit,
            ...searchArgs(filters, ['from', 'after', 'before']),
        );
    };
    actions.append(button('Context', () => navigate(1, 1)));
}
const views = {};
views.Chats = async (parent, snap) => {
    const matches = new Map((await hits()).map((h) => [h.key, h]));
    if (!activeQuery) parent.append(button('VS Code windows', () => showTab('Windows')));
    const byProject = new Map();
    for (const r of snap.rows || []) {
        if (
            (scope.value === 'review' && !r.unread?.length) ||
            (['working', 'waiting'].includes(scope.value) && r.state !== scope.value)
        )
            continue;
        if (!matchesChat(r, matches.has(r.key))) continue;
        if (!byProject.has(r.project)) byProject.set(r.project, section(parent, r.project));
        const a = row(
            byProject.get(r.project),
            r.title,
            r.provider + ' · ' + (r.unread?.join(', ') || r.state),
        );
        openChat(a, r);
        copy(a, r.title);
        if (r.unread?.length) action(a, 'Mark reviewed', 'ack', r.key, snap.cutoff);
        if (r.limited)
            a.append(
                button(r.provider === 'claude' ? 'Copy continuation' : 'Continue', async () => {
                    const result = await cli('continue', r.key);
                    if (result.paste) {
                        await rpc('copy', result.paste);
                        notice('Continuation copied. Open the chat and paste it into the input.');
                    } else notice('Continuation queued');
                }),
            );
        if (matches.has(r.key)) snippet(a, matches.get(r.key));
    }
    if (!byProject.size) empty(parent, 'No matching open chats.');
    const checklist = await cached('checklists', () => rpc('read', 'checklists'));
    if (!activeQuery && Object.keys(checklist.folders || {}).length) {
        const g = group(parent, 'Project checklists');
        for (const [folder, entry] of Object.entries(checklist.folders)) {
            const project = group(g, folder);
            for (const f of entry.files || []) {
                const file = group(
                    project,
                    (f.title || f.name) + ' · ' + f.done + '/' + (f.done + f.open) + ' done',
                );
                if (f.next) row(file, 'Next', f.next);
                facts(file, { waiting: f.waiting, user: f.user, deferred: f.deferred, links: f.links });
                copy(file, f.path);
            }
        }
    }
};
views.Windows = async (parent, snap) => {
    parent.append(button('New VS Code window', () => rpc('newWindow')));
    for (const w of snap.windows || []) {
        if (w.kind || !textMatch(w.workspace, ...(w.roots || []))) continue;
        const a = row(
            parent,
            w.workspace || (w.roots || []).join(', ') || 'Untitled window',
            (w.roots || []).join(' · '),
        );
        action(a, 'Bring forward', 'focus-window', w.id);
    }
    parent.append(button('Saved chats', () => showTab('History')));
};
views.History = async (parent) => {
    const history = await cache.get('history'),
        matches = new Map((await hits()).map((h) => [h.key, h]));
    for (const r of history) {
        if ((scope.value && r.folder !== scope.value) || !matchesChat(r, matches.has(r.key))) continue;
        const a = row(parent, r.title, r.project + ' · ' + r.provider + ' · ' + fmtDate(r.last));
        const open = snapshot.rows?.find((x) => x.key === r.key);
        if (open) openChat(a, open);
        else if (r.available) action(a, 'Resume', 'resume', r.key);
        action(a, 'Transcript', 'transcript', r.key);
        action(a, 'Export Markdown', 'export', r.key);
        action(a, 'Export HTML', 'export', r.key, '--format', 'html');
        if (matches.has(r.key)) snippet(a, matches.get(r.key));
    }
};
views.Git = async (parent, snap) => {
    await rpc('watchGit');
    for (const g of snap.git?.repos || []) {
        if (!textMatch(g.name, g.branch, g.subject)) continue;
        const a = row(
            parent,
            g.name,
            g.error ||
                [
                    g.branch,
                    (g.ahead ?? 0) + ' ahead',
                    (g.behind ?? 0) + ' behind',
                    (g.staged ?? 0) + ' staged',
                    (g.modified ?? 0) + ' modified',
                    (g.untracked ?? 0) + ' untracked',
                    g.subject,
                ]
                    .filter(Boolean)
                    .join(' · '),
        );
        const w = snap.windows.find((w) => w.roots?.some((p) => g.folders?.includes(p)));
        if (g.web) a.append(button('Repository', () => rpc('openLink', g.web)));
        if (g.pull?.url) a.append(button('Pull request', () => rpc('openLink', g.pull.url)));
        if (w) action(a, 'Source Control', 'show-scm', w.id);
        if (g.diff || g.pull || g.pull_error)
            facts(group(a.parentElement, 'Changes and pull request'), {
                diff: g.diff,
                pull: g.pull,
                error: g.pull_error,
            });
    }
};
views.Messages = async (parent, snap) => {
    for (const m of snap.messages?.recent || []) {
        if (!textMatch(m.body, m.sender_title, m.recipient_title)) continue;
        const a = row(
            parent,
            m.sender_title + ' → ' + m.recipient_title,
            fmtDate(m.at) + ' · ' + (m.read_at ? 'Read' : 'Unread') + '\n' + m.body,
        );
        copy(a, m.body);
        const r = snap.rows.find((r) => r.key === m.recipient);
        if (r) openChat(a, r);
    }
    for (const l of snap.messages?.held || [])
        action(
            row(parent, 'Conversation limit', l.sender + ' → ' + l.recipient),
            'Reset limit',
            'reset-limit',
            l.sender,
            l.recipient,
        );
    for (const s of snap.messages?.senders || [])
        if (s.hourly >= s.limit)
            action(
                row(parent, s.title, s.hourly + '/' + s.limit + ' sent'),
                'Raise hourly limit',
                'raise-limit',
                s.sender,
            );
    if (snap.messages?.refusals?.length) facts(group(parent, 'Recent refusals'), snap.messages.refusals);
    if (snap.rows?.length) ticketForm(parent, snap, true);
};
function ticketForm(parent, snap, delivery = false) {
    const form = node('form');
    group(parent, delivery ? 'Schedule a message' : 'New ticket').append(form);
    const note = node('textarea');
    note.required = true;
    note.placeholder = delivery ? 'Message' : 'Task';
    form.append(note);
    const folders = Array.from(new Set((snap.windows || []).flatMap((w) => w.roots || []))).map((p) => [
        p,
        p,
    ]);
    const project = select('Project', [['', 'Choose project'], ...folders], '');
    form.append(project);
    const to = select(
        'Recipient',
        [
            ['', delivery ? 'Choose a chat' : 'No delivery'],
            ...(snap.rows || []).map((r) => [r.key, r.project + ' · ' + r.title]),
        ],
        '',
    );
    form.append(to);
    const after = node('input');
    after.placeholder = 'Wait for (optional): date:+2h, queues, reset:codex, ticket:4';
    form.append(after);
    const repeat = node('input');
    repeat.placeholder = 'Repeat interval (optional)';
    form.append(repeat);
    const submit = node('button', delivery ? 'Schedule' : 'Add ticket');
    form.append(submit);
    form.onsubmit = async (e) => {
        e.preventDefault();
        if (!project.value || (delivery && !to.value)) {
            notice('Choose a project' + (delivery ? ' and chat.' : '.'));
            return;
        }
        const args = ['ticket', 'add', note.value, '--project', project.value];
        if (to.value) args.push('--to', to.value);
        for (const wait of after.value
            .split(',')
            .map((x) => x.trim())
            .filter(Boolean))
            args.push('--after', wait);
        if (repeat.value) args.push('--repeat', repeat.value);
        submit.disabled = true;
        try {
            await cli(...args);
            notice(delivery ? 'Message scheduled' : 'Ticket added');
            await load();
        } catch (e) {
            notice(String(e));
        } finally {
            submit.disabled = false;
        }
    };
}
views.Tickets = async (parent, snap) => {
    ticketForm(parent, snap);
    for (const t of [...(snap.tickets?.open || []), ...(snap.tickets?.closed || [])]) {
        if (!textMatch(t.body, t.project, t.id)) continue;
        const a = row(
            parent,
            '#' + t.id + ' · ' + t.body,
            [
                t.project,
                t.ready ? 'Ready' : t.status,
                ...(t.waiting || []).map((w) => (typeof w === 'string' ? w : w.label)),
            ]
                .filter(Boolean)
                .join(' · '),
        );
        copy(a, t.prompt || t.body);
        if (t.status === 'open') {
            action(a, 'Start in Claude', 'ticket', 'start', t.id);
            action(a, 'Mark started', 'ticket', 'take', t.id);
        }
        if (['open', 'started'].includes(t.status)) {
            action(a, 'Done', 'ticket', 'done', t.id);
            action(a, 'Drop', 'ticket', 'drop', t.id);
        } else action(a, 'Reopen', 'ticket', 'reopen', t.id);
    }
};
function meter(parent, label, used, total) {
    if (!(total > 0) || used == null) return;
    const fraction = Math.round((100 * used) / total);
    const text = node('label', label + ' · ' + fraction + '%');
    const bar = node('progress');
    bar.max = 100;
    bar.value = Math.min(100, fraction);
    text.append(bar);
    parent.append(text);
}
function facts(parent, obj) {
    for (const [key, value] of Object.entries(obj || {})) {
        if (value == null || value === '') continue;
        const title = key.replaceAll('_', ' ');
        if (typeof value === 'object') {
            if (Object.keys(value).length) {
                const detail = group(
                    parent,
                    Array.isArray(obj)
                        ? value.name || value.title || value.project || String(+key + 1)
                        : title,
                );
                detail.addEventListener('toggle', () => {
                    if (detail.open && detail.children.length === 1) facts(detail, value);
                });
            }
        } else row(parent, title, String(value));
    }
}
views.Quota = async (parent, snap) => {
    for (const [provider, q] of Object.entries(snap.usage || {})) {
        const g = section(parent, provider + ' · ' + fmtDate(q.as_of));
        for (const l of q.limits || []) {
            const a = row(
                g,
                l.name,
                l.expired
                    ? 'Reset since last reading'
                    : Math.floor(l.left) + '% left · resets ' + fmtDate(l.resets_at),
            );
            const p = node('progress');
            p.max = 100;
            p.value = l.percent;
            a.before(p);
            if (l.at_reset != null || l.days?.length)
                facts(group(a.parentElement, 'Forecast and daily usage'), {
                    projected_at_reset: l.at_reset,
                    estimated_exhaustion: fmtDate(l.runs_out_at),
                    days: l.days,
                });
        }
    }
    if (snap.costs)
        facts(group(parent, 'Estimated cost at API prices'), {
            today: snap.costs.today,
            week: snap.costs.week,
            models: snap.costs.models,
        });
    if (snap.usage_error || snap.costs_error) empty(parent, snap.usage_error || snap.costs_error);
};
views.Info = async (parent) => {
    const result = await cached('info:' + scope.value, () =>
        cli('info', ...(scope.value ? ['--project', scope.value] : [])),
    );
    const skills = section(parent, 'Skills');
    for (const s of result.skills || [])
        if (textMatch(s.name, s.description))
            row(skills, s.name, s.providers.join(', ') + ' · ' + s.description);
    const hooks = section(parent, 'Hooks');
    for (const h of result.hook_inventory?.items || [])
        if (textMatch(h.name, h.action, h.status, ...h.events)) {
            const el = group(hooks, h.name + ' · ' + h.provider + ' · ' + h.status);
            row(
                el,
                'When',
                h.triggers
                    .map((t) => [t.event, t.matcher, t.condition].filter(Boolean).join(' · '))
                    .join('\n'),
            );
            row(el, 'Effect', h.description || h.action);
            row(el, 'Source', h.path);
        }
    for (const w of result.hook_inventory?.warnings || []) empty(hooks, w);
    facts(group(parent, 'Agent Bar health'), result.health);
    facts(group(parent, 'Instruction files'), result.instructions);
};
views.Queues = async (parent, snap) => {
    if (snap.scheduler !== 'on' || Date.now() / 1000 - snap.queue_updated > 120)
        empty(parent, 'Queue readings are out of date. Check the connected ROTA collector.');
    const projects = new Map();
    const workers = (q) =>
        q.finished_at
            ? 0
            : (q.workers || '')
                  .split(' ')[0]
                  .split('-')
                  .reduce((sum, x) => sum + (Number(x) || 0), 0);
    for (const q of snap.queues || []) {
        if (!projects.has(q.project)) projects.set(q.project, []);
        projects.get(q.project).push(q);
    }
    for (const [name, queues] of projects) {
        const visible = queues.filter((q) => textMatch(name, q.label, q.number));
        if (!visible.length) continue;
        const count = snap.queue_counts?.[name] || { done: 0, total: 0 };
        const project = group(
            parent,
            name +
                ' · ' +
                queues.reduce((n, q) => n + workers(q), 0) +
                ' workers · ' +
                count.done +
                '/' +
                count.total +
                ' finished',
        );
        if (activeQuery) project.open = true;
        if (count.done) action(project, 'Mark seen', 'clear-queues', name);
        for (const q of visible) {
            const priority = /(?:^|\s)P(-?\d+)/.exec(q.workers || '')?.[1];
            const a = row(
                project,
                [q.number, q.label || q.id].filter((v) => v != null).join(' · '),
                [
                    q.state,
                    q.done + '/' + q.total + ' jobs',
                    workers(q) + ' workers',
                    q.eta > 0 ? 'ETA ' + Math.ceil(q.eta / 60) + ' min' : '',
                    priority != null ? 'Priority ' + priority : '',
                    q.failed > 0 ? q.failed + ' failed' : '',
                ]
                    .filter(Boolean)
                    .join(' · '),
            );
            meter(a.parentElement, 'Finished', q.done, q.total);
            a.append(button('Adjust', () => schedulerControls(a.parentElement, 'queues', 'queue', q.id)));
            a.append(
                button('Dependencies', async () => {
                    const deps = await cli('queue-dependencies', '--ids', ...visible.map((v) => v.id));
                    const d = group(a.parentElement, 'Dependencies');
                    d.open = true;
                    const refs = deps.links?.[q.id] || [];
                    const downstream = deps.dependents?.[q.id] || [];
                    if (deps.errors?.[q.id]) empty(d, deps.errors[q.id]);
                    if (!refs.length && !downstream.length && !deps.errors?.[q.id])
                        empty(d, 'No dependencies');
                    for (const ref of refs)
                        row(d, 'Needs ' + (ref.number ?? ref.id), ref.detail || ref.state);
                    for (const id of downstream) {
                        const item = snap.queues.find((v) => v.id === id);
                        row(d, 'Needed by ' + (item?.number ?? id), item?.label);
                    }
                }),
            );
            facts(group(a.parentElement, 'Queue details'), q);
        }
    }
    const pool = group(parent, 'Pool and hosts');
    pool.append(button('Pool controls', () => schedulerControls(pool, 'queues', 'pool', null)));
    pool.append(
        button('Host controls', async () => {
            const described = await rpc('scheduler', 'queues', 'describe');
            for (const h of described.hosts || [])
                pool.append(button(h.id, () => schedulerControls(pool, 'queues', 'host', h.id)));
        }),
    );
};
views.Cluster = async (parent) => {
    const cluster = await rpc('read', 'cluster');
    empty(
        parent,
        (Date.now() / 1000 - cluster.updated > 60 ? 'Last reading is stale · ' : 'Updated ') +
            fmtDate(cluster.updated),
    );
    const failures = (cluster.queues || []).filter((q) => q.failed > 0);
    if (failures.length) {
        const g = section(parent, 'Failed jobs');
        for (const q of failures) {
            const msg = [q.project, q.label, q.failed + ' failed', q.failed_at, q.state]
                .filter(Boolean)
                .join(' · ');
            copy(row(g, q.project, msg), msg);
        }
    }
    for (const h of cluster.hosts || []) {
        if (!textMatch(h.id)) continue;
        const a = row(parent, h.id, h.ok ? (h.slots ?? '?') + ' job slots' : h.error || 'Unreachable');
        if (h.ok) {
            meter(a.parentElement, 'CPU', h.cpu?.busy_pct, 100);
            meter(a.parentElement, 'Memory', h.memory?.used_bytes, h.memory?.total_bytes);
        }
        a.append(button('Adjust', () => schedulerControls(a.parentElement, 'cluster', 'host', h.id)));
        if (h.disk) facts(group(a.parentElement, 'Disk and mount'), { disk: h.disk, mount: h.mount });
        a.append(
            button('Projects and job slots', async () => {
                const d = await cli('node', h.id);
                const g = group(a.parentElement, h.id + ' allocations');
                g.open = true;
                for (const p of d.projects || []) {
                    const el = section(g, p.project + ' · ' + p.jobs + ' jobs');
                    meter(el, 'CPU slots', p.cpu_slots, d.cpu_slots);
                    meter(el, 'Reserved memory', p.memory_mib * 1048576, d.memory_bytes);
                }
                facts(g, { queues: d.queues, state: d.state, events: d.events, error: d.allocations_error });
            }),
        );
    }
    if (cluster.shared) facts(group(parent, 'Shared storage'), cluster.shared);
};
views.Settings = async (parent) => {
    const pos = section(parent, 'Placement');
    pos.append(
        select(
            'Bar position',
            [
                ['menu', 'Native menu bar'],
                ['top', 'Second row at top'],
                ['left', 'Left sidebar'],
                ['right', 'Right sidebar'],
                ['bottom', 'Bottom, above the Dock'],
            ],
            settings.position,
            async (value) => {
                try {
                    await rpc('position', value);
                } catch (e) {
                    notice(String(e));
                }
            },
        ),
    );
    if (settings.position !== 'menu')
        row(
            pos,
            'Window layout',
            settings.trusted
                ? settings.fit
                    ? 'Make room in the front window'
                    : 'Keep existing window sizes'
                : 'Accessibility access allows Agent Bar to fit windows beside it.',
        ).append(
            button(settings.trusted ? 'Change' : 'Allow Accessibility…', async () => {
                await rpc('fit');
                await load();
            }),
        );
    const ext = section(parent, 'Optional extensions');
    for (const [key, label] of [
        ['queues', 'Queues'],
        ['cluster', 'Cluster'],
    ]) {
        const a = row(
            ext,
            label,
            settings[key] ? 'Connected' : 'Connect a local or mounted ROTA collector folder.',
        );
        a.append(
            button(settings[key] ? 'Disconnect' : 'Connect…', async () => {
                await rpc('extension', key, settings[key] ? 'remove' : 'connect');
                await load();
            }),
        );
    }
    const integrations = section(parent, 'Collector settings');
    for (const [key, title, defaultOn] of [
        ['git', 'Git status', true],
        ['pullRequests', 'Pull requests', false],
        ['messages', 'Agent messages', true],
        ['claudeUsage', 'Fetch Claude limits', false],
        ['costs', 'Estimate API costs', true],
        ['resumeCodex', 'Resume Codex after reset', false],
        ['resumeClaude', 'Resume Claude after reset', false],
    ]) {
        const on = settings.collector[String(key)] ?? defaultOn;
        row(integrations, title).append(
            button(on ? 'On' : 'Off', async () => {
                await rpc('setting', key, !on);
                await load();
            }),
        );
    }
    parent.append(button('Quit Agent Bar', () => rpc('quit')));
};
$('prefs').onclick = () => showTab(tab === 'Settings' ? 'Chats' : 'Settings');
$('refresh').onclick = async () => {
    try {
        cache.clear();
        if (tab === 'History') await cli('inventory');
        await load();
    } catch (e) {
        notice(String(e));
    }
};
search.oninput = () => {
    clearTimeout(timer);
    timer = setTimeout(load, 220);
};
scope.onchange = load;
