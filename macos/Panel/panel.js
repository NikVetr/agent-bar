'use strict';
/** @param {string} id */
function $(id) {
    const element = document.getElementById(id);
    if (!element) throw Error('Missing dashboard element #' + id);
    return element;
}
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
const limitDialog = /** @type {HTMLDialogElement} */ ($('limit-dialog'));
const cap = /** @type {HTMLInputElement} */ ($('limit-cap'));
const hours = /** @type {HTMLInputElement} */ ($('limit-hours'));
const permanent = /** @type {HTMLInputElement} */ ($('limit-permanent'));
permanent.onchange = () => {
    hours.disabled = permanent.checked;
    cap.min = String(permanent.checked ? 10 : snapshot.messages?.limits?.permanent || 10);
};
$('message-actions').append(button('Raise limits', () => {
    limitDialog.querySelector('form').reset();
    hours.disabled = false;
    cap.min = String(snapshot.messages?.limits?.permanent || 10);
    cap.value = String(Math.max(20, snapshot.messages?.limits?.hourly || 0));
    limitDialog.showModal();
    cap.select();
}));
action($('message-actions'), 'Reset all limits', 'reset-all-limits');
async function raiseLimits(reset) {
    if (!limitDialog.querySelector('form').reportValidity()) return;
    const duration = permanent.checked ? ['--permanent'] : ['--hours', hours.valueAsNumber];
    limitDialog.close();
    await cli('raise-all-limits', cap.valueAsNumber, ...duration, ...(reset ? ['--reset'] : []));
    notice(reset ? 'Limits updated and counts reset' : 'Limits updated');
    await load();
}
limitDialog.querySelector('.actions').append(
    button('Cancel', () => limitDialog.close()),
    button('Raise', () => raiseLimits(false)),
    button('Raise & Reset', () => raiseLimits(true)),
);
async function showTab(name) {
    clearTimeout(timer);
    limitDialog.close();
    $('message-actions').hidden = name !== 'Messages';
    if (name === 'working' || name === 'waiting') {
        stateFilter = name;
        name = 'Chats';
    } else stateFilter = '';
    if (name !== tab || search.value || scope.value) body.replaceChildren();
    tab = name;
    search.value = '';
    scope.replaceChildren();
    notice();
    await load();
}
window.showTab = showTab;
window.refreshPanel = async () => {
    if (busy || ['Settings', 'Info', 'History'].includes(tab)) return;
    if (tab !== 'Queues' &&
        (search.value || body.querySelector('details[open]') ||
            body.contains(document.activeElement) || document.activeElement === scope))
        return;
    if (search.value.trim() !== activeQuery) return;
    cache.delete('checklists');
    await load(true);
};
async function load(automatic = false) {
    const token = ++revision,
        current = tab,
        query = search.value.trim();
    try {
        const [snap, prefs] = await Promise.all([
            rpc('read', 'snapshot').catch((error) => ({ rows: [], windows: [], error: String(error) })),
            rpc('read', 'settings'),
        ]);
        if (token !== revision) return;
        if (activeQuery !== query) notice();
        if (Array.isArray(snap.rows))
            snap.rows = snap.rows.filter(
                (r) =>
                    r &&
                    typeof r.key === 'string' &&
                    typeof r.window === 'string' &&
                    typeof r.project === 'string' &&
                    typeof r.title === 'string' &&
                    typeof r.provider === 'string' &&
                    typeof r.state === 'string',
            );
        snapshot = snap;
        body.dataset.view = current;
        settings = prefs;
        activeQuery = query;
        const summary = $('summary');
        summary.replaceChildren();
        if (snap.error || Date.now() / 1000 - snap.updated > 25)
            summary.textContent = snap.error ? 'Collector unavailable' : 'Collector stopped updating';
        else
            for (const [key, name] of [
                ['review', 'need review'],
                ['working', 'working'],
                ['waiting', 'waiting'],
            ]) {
                const item = node('span', null, 'count');
                item.dataset.state = key;
                item.append(
                    node('b', snap.counts?.[key] ?? 0),
                    document.createTextNode(
                        ' ' + (key === 'review' && snap.counts?.review === 1 ? 'needs review' : name),
                    ),
                );
                summary.append(item);
            }
        if (prefs.skippedChats) summary.append(node('span', prefs.skippedChats + ' unreadable'));
        $('prefs').setAttribute('aria-pressed', String(current === 'Settings'));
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
        if (token !== revision || (automatic && (busy || query !== search.value.trim()))) return;
        const offset = body.scrollTop;
        if (automatic && current === 'Queues' && snap.error) return;
        if (automatic && current === 'Queues') refreshQueues(container);
        else body.replaceChildren(container);
        if (!body.children.length) empty(body, query ? 'No matches.' : 'Nothing to show yet.');
        if (automatic) body.scrollTop = offset;
    } catch (e) {
        if (token === revision) {
            notice(String(e.message || e));
            if (!automatic) body.replaceChildren();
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
    filters.provider = filters.provider?.toLowerCase();
    if (filters.from && !['user', 'agent'].includes(filters.from))
        throw Error('Use from:user or from:agent.');
    for (const key of ['after', 'before']) {
        if (filters[key] && dateLimit(filters[key]) == null)
            throw Error(key + ': enter a date (YYYY-MM-DD) or an age such as 12h, 7d or 2w.');
    }
    return { words, filters };
}
function searchArgs(filters, keys) {
    return keys.flatMap((key) => (filters[key] ? ['--' + key, filters[key]] : []));
}
function dateLimit(value) {
    if (!value) return null;
    const ago = /^(\d+)([hdw])$/.exec(value);
    if (ago) return Date.now() / 1000 - Number(ago[1]) * { h: 3600, d: 86400, w: 604800 }[ago[2]];
    if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) return null;
    const date = new Date(value + 'T00:00:00');
    const [, month, day] = value.split('-').map(Number);
    return date.getMonth() + 1 === month && date.getDate() === day ? date.getTime() / 1000 : null;
}
function matchesChat(r, hit, lookup) {
    const { words, filters } = lookup;
    if (filters.provider && r.provider?.toLowerCase() !== filters.provider) return false;
    if (hit) return true;
    const last = r.last ?? r.state_at ?? 0,
        since = dateLimit(filters.after),
        before = dateLimit(filters.before);
    if ((since != null && last < since) || (before != null && (r.started ?? last) >= before)) return false;
    const folders = r.folder ? [r.folder] : r.roots?.length ? r.roots : [r.project || ''];
    const repo = filters.repo?.toLowerCase().replace(/\/$/, '');
    if (
        repo &&
        !folders.some((f) => {
            const path = f.toLowerCase();
            return path === repo || path.startsWith(repo + '/') || path.split('/').includes(repo);
        })
    )
        return false;
    return (
        !(words && filters.from) &&
        [r.title, r.project, r.provider, ...folders].some((v) =>
            String(v || '')
                .toLowerCase()
                .includes(words.toLowerCase()),
        )
    );
}
async function hits({ words, filters }) {
    if (!words) return [];
    const args = ['search-history', ...searchArgs(filters, ['from', 'provider', 'after', 'before', 'repo'])];
    if (tab === 'History' && scope.value && !filters.repo) args.push('--repo', scope.value);
    args.push('--', words);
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
            '--conversation',
            hit.key,
            '--message',
            message,
            ...searchArgs(filters, ['from', 'after', 'before']),
        ];
        if (occurrence) args.push('--hit', occurrence);
        const c = (await cli(...args, '--', query)).context;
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
            '--message',
            c.message,
            '--hit',
            c.hit,
            ...searchArgs(filters, ['from', 'after', 'before']),
            '--',
            hit.key,
            query,
        );
    };
    actions.append(button('Context', () => navigate(1, 1)));
}
const views = {};
views.Chats = async (parent, snap) => {
    const lookup = chatQuery();
    const matches = new Map((await hits(lookup)).map((h) => [h.key, h]));
    if (!activeQuery) parent.append(button('VS Code windows', () => showTab('Windows')));
    const byProject = new Map();
    for (const r of snap.rows || []) {
        if (
            (scope.value === 'review' && !r.unread?.length) ||
            (['working', 'waiting'].includes(scope.value) && r.state !== scope.value)
        )
            continue;
        if (!matchesChat(r, matches.has(r.key), lookup)) continue;
        if (!byProject.has(r.project)) byProject.set(r.project, section(parent, r.project));
        const a = row(
            byProject.get(r.project),
            r.title,
            r.provider + ' · ' + (r.unread?.join(', ') || r.state),
        );
        a.parentElement.dataset.provider = r.provider;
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
    const lookup = chatQuery(),
        history = await cache.get('history');
    const matches = new Map((await hits(lookup)).map((h) => [h.key, h]));
    const openChats = new Map((snapshot.rows || []).filter((r) => r.target).map((r) => [r.key, r]));
    const results = history.filter(
        (r) => (!scope.value || scope.value === r.folder) && matchesChat(r, matches.has(r.key), lookup),
    );
    function drawChat(parent, r) {
        const a = row(parent, r.title, r.project + ' · ' + r.provider + ' · ' + fmtDate(r.last));
        a.parentElement.dataset.provider = r.provider;
        const open = openChats.get(r.key);
        if (open) openChat(a, open);
        else if (r.available) action(a, 'Resume', 'resume', r.key);
        action(a, 'Transcript', 'transcript', r.key);
        action(a, 'Export Markdown', 'export', r.key);
        action(a, 'Export HTML', 'export', r.key, '--format', 'html');
        if (matches.has(r.key)) snippet(a, matches.get(r.key));
    }
    function page(target, items, start = 0) {
        const end = Math.min(start + 40, items.length);
        for (const chat of items.slice(start, end)) drawChat(target, chat);
        if (end < items.length) {
            const more = button('Show more (' + (items.length - end) + ')', () => {
                const container = more.parentNode;
                more.remove();
                page(container, items, end);
            });
            target.append(more);
        }
    }
    if (activeQuery || scope.value) {
        page(parent, results);
        return;
    }
    const projects = new Map();
    for (const chat of results) {
        if (!projects.has(chat.folder)) projects.set(chat.folder, []);
        projects.get(chat.folder).push(chat);
    }
    for (const [folder, items] of projects) {
        const details = group(parent, (items[0].project || folder) + ' · ' + items.length);
        details.firstElementChild.title = folder;
        details.addEventListener('toggle', () => {
            if (details.open && details.children.length === 1) page(details, items);
        });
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
    const limits = snap.messages?.limits;
    if (limits && (limits.until || limits.hourly !== 10)) {
        const end = limits.until ? 'until ' + fmtDate(limits.until) : 'permanently';
        parent.append(node('h2', `All chats · ${limits.hourly} per hour and per recipient · ${end}`));
    }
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
    for (const s of snap.messages?.senders || []) {
        const actions = row(parent, s.title || s.sender, s.hourly + ' of ' + s.limit + ' sent this hour');
        if (s.hourly >= s.limit && s.limit < limits?.raised) action(actions, 'Raise hourly limit', 'raise-limit', s.sender);
    }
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
        if (!textMatch(t.body, t.project, t.id, t.deliver_title, t.deliver_to, t.delivery_error)) continue;
        const scheduled = t.status === 'open' && t.deliver_to;
        let status = t.ready ? 'Ready' : t.status;
        if (scheduled) {
            status = t.dispatching ? 'Sending' : t.delivery_error ? 'Delivery failed' : 'Scheduled';
            if (t.message_id) status = 'Delivered · Message #' + t.message_id;
            status += ' · To ' + (t.deliver_title || t.deliver_to);
            if (t.delivery_error && !t.dispatching) {
                status += (t.message_id ? ' · Notification failed · ' : ' · ') + t.delivery_error;
                if (t.retry_at) status += ' · Retry ' + fmtDate(t.retry_at);
            }
        }
        const a = row(
            parent,
            '#' + t.id + ' · ' + t.body,
            [
                t.project,
                status,
                ...(t.waiting || []).map((w) => (typeof w === 'string' ? w : w.label)),
            ]
                .filter(Boolean)
                .join(' · '),
        );
        copy(a, t.prompt || t.body);
        if (t.dispatching) continue;
        if (t.status === 'open' && !scheduled) {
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
                    estimated_exhaustion: l.runs_out_at < l.resets_at ? fmtDate(l.runs_out_at) : '',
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
// Keep the live editor, selection and scroll position in the document. Never
// transfer a draft or a pending confirmation to a different queue run.
/** @param {DocumentFragment} next */
function refreshQueues(next) {
    const projects = new Map(Array.from(body.querySelectorAll('details[data-project]'),
        (el) => [el.getAttribute('data-project'), el]));
    body.querySelectorAll(':scope > .empty').forEach((el) => el.remove());
    const pool = body.querySelector(':scope > details:not([data-project])');
    if (!pool) return body.replaceChildren(next);
    const warning = next.querySelector('.empty');
    if (warning) body.prepend(warning);
    for (const fresh of next.querySelectorAll('details[data-project]')) {
        const key = fresh.getAttribute('data-project');
        const project = projects.get(key);
        if (!project) {
            pool.before(fresh);
            continue;
        }
        projects.delete(key);
        const summary = project.querySelector('summary');
        const updatedSummary = fresh.querySelector('summary');
        if (!summary || !updatedSummary) throw Error('Missing queue project summary');
        summary.textContent = updatedSummary.textContent;
        const mark = fresh.querySelector(':scope > button');
        const previousMark = project.querySelector(':scope > button');
        if (!mark) previousMark?.remove();
        else if (!previousMark) summary.after(mark);
        const rows = new Map(Array.from(project.querySelectorAll('[data-queue]'),
            (el) => [el.getAttribute('data-queue'), el]));
        for (const update of fresh.querySelectorAll('[data-queue]')) {
            const id = update.getAttribute('data-queue');
            const row = rows.get(id);
            if (!row) {
                project.append(update);
                continue;
            }
            rows.delete(id);
            for (const field of ['.title', '.meta']) {
                const label = row.querySelector(field);
                const value = update.querySelector(field);
                if (label && value) label.textContent = value.textContent;
            }
            row.querySelector(':scope > label')?.remove();
            const progress = update.querySelector(':scope > label');
            const actions = row.querySelector('.actions');
            const commands = update.querySelector('.actions');
            if (!actions || !commands) throw Error('Missing queue controls');
            if (progress) actions.after(progress);
            if (!actions.querySelector('.queue-confirm') && !actions.contains(document.activeElement))
                actions.replaceWith(commands);
            const facts = row.querySelector('details');
            const latest = update.querySelector('details');
            if (facts && latest) {
                latest.open = facts.open;
                facts.replaceWith(latest);
            }
        }
        for (const row of rows.values()) row.remove();
    }
    for (const project of projects.values()) project.remove();
}
views.Queues = async (parent, snap) => {
    const fresh = snap.scheduler === 'on' && Date.now() / 1000 - snap.queue_updated <= 120;
    const description = fresh && snap.queues?.length ? await describeQueues() : null;
    const active = new Map((description?.queues || []).map((q) => [q.snapshot_id, q]));
    if (!fresh)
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
        project.dataset.project = name;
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
            a.parentElement.dataset.queue = JSON.stringify([q.id, q.started]);
            meter(a.parentElement, 'Finished', q.done, q.total);
            queueButtons(a, q, description, active.get(q.id));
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
    if (cluster.readError) empty(parent, 'Could not refresh cluster status · ' + cluster.readError);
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
                    if (p.memory_mib == null) empty(el, 'Sampled memory unavailable');
                    else meter(el, 'Sampled memory', p.memory_mib * 1048576, d.memory_bytes);
                }
                facts(g, { queues: d.queues, state: d.state, events: d.events, error: d.allocations_error });
            }),
        );
    }
    if (cluster.shared) facts(group(parent, 'Shared storage'), cluster.shared);
};
views.Settings = async (parent) => {
    const pos = section(parent, 'Placement');
    pos.append(node('p', settings.display || 'Main display', 'meta'));
    const positions = node('div', null, 'placements');
    positions.setAttribute('role', 'group');
    positions.setAttribute('aria-label', 'Bar position');
    for (const [value, label] of [
        ['menu', 'Menu bar'],
        ['top', 'Top row'],
        ['left', 'Left'],
        ['right', 'Right'],
        ['bottom', 'Bottom'],
    ]) {
        const item = button(label, async () => {
            await rpc('position', value);
        });
        const icon = node('span', null, 'placement-icon');
        icon.setAttribute('aria-hidden', 'true');
        item.prepend(icon);
        item.dataset.position = value;
        item.setAttribute('aria-pressed', String(settings.position === value));
        positions.append(item);
    }
    pos.append(positions);
    if (settings.position !== 'menu') {
        const hint = !settings.fit
            ? 'The bar stays in front of windows.'
            : settings.trusted
              ? 'Windows fit beside the bar. If a window can’t fit, the controls move to the menu bar.'
              : 'Allow Accessibility to fit windows beside the bar. Until then, overlapping windows move the controls to the menu bar.';
        row(pos, 'Window layout', hint).append(
            button(
                settings.trusted
                    ? settings.fit
                        ? 'Turn off fitting'
                        : 'Fit windows'
                    : 'Allow Accessibility…',
                async () => {
                    await rpc('fit');
                    await load();
                },
            ),
        );
    }
    if (['left', 'right'].includes(settings.position)) {
        const move = node('input');
        move.type = 'checkbox';
        move.checked = settings.moveDesktopWidgets;
        move.setAttribute('aria-label', 'Move desktop widgets');
        move.onchange = async () => {
            try { await rpc('moveDesktopWidgets', move.checked); }
            catch (error) { move.checked = !move.checked; notice(String(error)); }
        };
        row(pos, 'Move desktop widgets', 'Make room when the sidebar opens. Requires Accessibility access.').append(move);
    }
    if (settings.position !== 'menu' && settings.barBackground) {
        const paint = settings.barBackground;
        const controls = row(pos, 'Bar background');
        const colors = node('div', null, 'bar-colors');
        const mode = select('Bar background', [
            ['automatic', 'Automatic'], ['wallpaper', 'Wallpaper'], ['solid', 'Solid color'], ['gradient', 'Gradient'],
        ], paint.mode, async () => {
            try {
                await savePaint();
                await load();
            } catch (error) { notice(String(error)); mode.value = paint.mode; }
        });
        function savePaint(command = 'barBackground') {
            return rpc(command, mode.value, first.color.value, last.color.value, first.opacity.value, last.opacity.value);
        }
        async function saveColorChange() {
            try { await savePaint(); }
            catch (error) { notice(String(error)); await load(); }
        }
        function colorStop(label, value, percent) {
            const group = node('div', null, 'color-stop');
            const colorLabel = node('label', label);
            const input = node('input');
            input.type = 'color';
            input.value = value;
            input.onchange = saveColorChange;
            colorLabel.append(input);
            const opacityLabel = node('label', 'Opacity');
            const opacity = node('input');
            opacity.type = 'range';
            opacity.min = '0';
            opacity.max = '100';
            opacity.value = percent;
            opacity.setAttribute('aria-label', label + ' opacity');
            const amount = node('span');
            function updateAmount() {
                amount.textContent = opacity.value + '%';
                opacity.setAttribute('aria-valuetext', amount.textContent);
            }
            updateAmount();
            opacity.oninput = () => {
                updateAmount();
                savePaint('previewBarBackground').catch((error) => notice(String(error)));
            };
            opacity.onchange = saveColorChange;
            opacityLabel.append(opacity, amount);
            group.append(colorLabel, opacityLabel);
            colors.append(group);
            return { group, color: input, opacity };
        }
        const first = colorStop(paint.mode === 'gradient' ? 'From' : 'Color', paint.start, paint.startOpacity ?? '100');
        const last = colorStop('To', paint.end, paint.endOpacity ?? '100');
        last.group.hidden = paint.mode !== 'gradient';
        colors.hidden = !['solid', 'gradient'].includes(paint.mode);
        controls.append(mode, colors);
    }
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
                if (key === 'queues') describedAt = 0;
                await load();
            }),
        );
    }
    if (settings.reviewEvents) {
        const groupEl = group(parent, 'Review buttons');
        const choices = node('div', null, 'review-choices');
        groupEl.append(choices);
        for (const reason of settings.reviewEvents) {
            const label = node('label');
            const check = node('input');
            check.type = 'checkbox';
            check.value = reason;
            check.checked = settings.quickReasons.includes(reason);
            check.onchange = async () => {
                const values = Array.from(choices.querySelectorAll('input:checked'), (input) => input.value);
                choices.inert = true;
                try {
                    await rpc('reviewEvents', ...values);
                } catch (e) {
                    check.checked = !check.checked;
                    notice(String(e));
                } finally {
                    choices.inert = false;
                }
            };
            label.append(check, document.createTextNode(reason));
            choices.append(label);
        }
    }
    const integrations = section(parent, 'Collector settings');
    const collector = settings.collector;
    for (const [key, title, defaultOn] of [
        ['git', 'Git status', true],
        ['pullRequests', 'Pull requests', false],
        ['messages', 'Agent messages', true],
        ['wake', 'Wake idle chats', false],
        ['claudeUsage', 'Fetch Claude limits', false],
        ['costs', 'Estimate API costs', true],
        ['resumeCodex', 'Resume Codex after reset', false],
        ['resumeClaude', 'Resume Claude after reset', false],
    ]) {
        const on = collector[String(key)] ?? defaultOn;
        const toggle = button('', async () => {
            await rpc('setting', key, !on);
            await load();
        });
        toggle.setAttribute('role', 'switch');
        toggle.setAttribute('aria-label', String(title));
        toggle.setAttribute('aria-checked', String(on));
        const needsWake = key === 'resumeClaude' && (collector.messages === false || collector.wake !== true);
        toggle.disabled = needsWake && !on;
        row(integrations, title, needsWake ? 'Requires Agent messages and Wake idle chats.' : '').append(toggle);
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
scope.onchange = () => load();
