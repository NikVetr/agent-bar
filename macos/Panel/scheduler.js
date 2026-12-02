// ROTA describes each editable field, validates the submitted value and checks
// the previously displayed pool and value before applying it.
function schedulerField(parent, field, current = field.value) {
    if (field.kind === 'action') return () => null;
    if (field.kind === 'group') {
        const fields = field.fields.map((f) => [
            f.name,
            schedulerField(parent, f, current?.[f.name] ?? f.value),
        ]);
        return () => Object.fromEntries(fields.map(([key, read]) => [key, read()]));
    }
    if (field.kind === 'host-map') {
        const hosts = field.hosts.map((host) => {
            const read = schedulerField(
                parent,
                { label: host, kind: 'text', optional: true },
                current?.[host] ?? '',
            );
            return [host, read];
        });
        return () =>
            Object.fromEntries(
                hosts
                    .map(([host, read]) => {
                        const v = read();
                        if (v != null && v !== 'off' && !/^-?\d+$/.test(v))
                            throw Error(host + ' needs a whole number or off');
                        return [host, v == null || v === 'off' ? v : Number(v)];
                    })
                    .filter(([, value]) => value != null),
            );
    }
    const label = node('label', field.label);
    parent.append(label);
    if (field.kind === 'choice') {
        const choices = field.choices.map((c, i) => [String(i), c.label]);
        const el = select(field.label, choices, String(field.choices.findIndex((c) => c.value === current)));
        label.append(el);
        return () => field.choices[Number(el.value)].value;
    }
    if (!['text', 'integer'].includes(field.kind)) throw Error('Unsupported ROTA field: ' + field.kind);
    const input = node('input');
    input.value = current ?? '';
    input.required = !field.optional;
    if (field.kind === 'integer') {
        input.type = 'number';
        input.step = '1';
        if (field.min != null) input.min = field.min;
        if (field.max != null) input.max = field.max;
    }
    label.append(input);
    return () => {
        if (!input.reportValidity()) throw Error('Check ' + field.label);
        return input.value === ''
            ? null
            : field.kind === 'integer'
              ? Number(input.value)
              : input.value.trim();
    };
}
async function schedulerControls(parent, source, kind, id) {
    const data = await rpc('scheduler', source, 'describe');
    if (data.protocol !== 1) throw Error('Unsupported ROTA control protocol');
    const entity =
        kind === 'pool'
            ? data.pool
            : (kind === 'queue' ? data.queues : data.hosts).find(
                  (e) => (kind === 'queue' ? e.snapshot_id : e.id) === id,
              );
    const details = group(parent, (entity?.label || id || 'Pool') + ' · Scheduler');
    details.open = true;
    if (!entity) {
        empty(details, 'No controls for this item.');
        return;
    }
    for (const fact of entity.facts || []) row(details, fact.label, fact.value);
    if (data.coordinator?.error) empty(details, data.coordinator.error);
    for (const c of entity.controls || []) {
        const g = group(details, c.label);
        empty(g, c.enabled ? c.help : c.disabled_reason || 'Unavailable');
        if (!c.enabled) continue;
        const read = schedulerField(g, c);
        const apply = async () => {
            const request = {
                protocol: 1,
                request_id: crypto.randomUUID(),
                source: 'agent-bar',
                target: { kind, id: entity.id },
                control: c.name,
                value: read(),
                expect: { pool_id: data.pool?.id ?? null, value: c.value },
            };
            const result = await rpc('scheduler', source, 'apply', JSON.stringify(request));
            if (result.protocol !== 1 || !result.ok)
                throw Error(result.error?.message || 'Scheduler refused the change');
            notice(result.message || 'Scheduler accepted the change');
            details.remove();
            await schedulerControls(parent, source, kind, id);
        };
        if (c.confirm || c.danger === 'irreversible') {
            const confirmation = group(g, c.confirm || 'Confirm ' + c.label.toLowerCase() + '?');
            confirmation.append(button('Confirm ' + c.label, apply));
        } else g.append(button(c.kind === 'action' ? c.label : 'Apply', apply));
    }
}
