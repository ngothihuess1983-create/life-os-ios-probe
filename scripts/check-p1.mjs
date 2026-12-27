/** Offline structural checks. Needs Node 24 and yaml 2. No Apple SDK type checking here. */
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { createRequire } from 'node:module';
import { DatabaseSync } from 'node:sqlite';
import assert from 'node:assert/strict';
import test from 'node:test';

const yaml = createRequire(import.meta.url)('yaml');
const read = path => readFileSync(new URL('../' + path, import.meta.url), 'utf8').replaceAll('\r\n', '\n');
const spec = yaml.parse(read('project.yml'));
const store = read('src/app/ProbeStore.swift');
const widget = read('src/widget/ProbeWidget.swift');
const dirs = ['app', 'shared', 'widget'];
const files = dirs.flatMap(dir => {
    const root = 'src/' + dir + '/';
    return readdirSync(new URL('../' + root, import.meta.url), { recursive: true })
        .map(file => root + file.replaceAll('\\', '/'));
});
const swift = files.filter(path => path.endsWith('.swift'));
const all = swift.map(read).join('\n');
const types = s => [...s.matchAll(/\b(?:struct|class|enum|actor|protocol)\s+([A-Z]\w*)/g)].map(m => m[1]).filter(name => name !== "CodingKeys");
const known = new Set(types(all));

function project(source, flag, missing = '') {
    const active = [true], out = [];
    for (const line of source.split('\n')) {
        const directive = line.trim();
        if (directive.startsWith('#if ')) {
            const checks = directive.slice(4).split(' && ');
            active.push(active.at(-1) && checks.every(c => c.startsWith('canImport(')
                ? c !== 'canImport(' + missing + ')' : c === flag));
        } else if (directive === '#else') {
            assert(active.length > 1);
            active[active.length - 1] = active.at(-2) && !active.at(-1);
        } else if (directive === '#endif') {
            assert(active.length > 1);
            active.pop();
        } else if (active.at(-1)) out.push(line);
    }
    assert.equal(active.length, 1);
    return out.join('\n');
}

function balanced(source) {
    // Ignore comments and literals. This is a delimiter check, not a Swift parser.
    const code = source.replace(/"""[\s\S]*?"""|#".*?"#|"(?:\\.|[^"\\])*"|\/\/[^\n]*/g, '');
    const open = [];
    for (const c of code.match(/[()[\]{}"]/g) ?? []) {
        if ('([{'.includes(c)) open.push(c);
        else assert.equal(open.pop(), ({')':'(', ']':'[', '}':'{'})[c] ?? 'bad quote');
    }
    assert.deepEqual(open, []);
}

function symbols(source) {
    const decl = types(source);
    assert.equal(new Set(decl).size, decl.length);
    assert.equal(source.match(/@main\b/g)?.length, 1);
    const words = new Set(source.match(/\b[A-Z]\w*/g));
    for (const name of known) if (words.has(name)) assert(decl.includes(name), 'missing ' + name);
    for (const m of source.matchAll(/\b(?:Day|SnapshotStore|ProbeStore\.shared|SyncDateCodec|AppGroupResolver|model|model\.db|hub|db|store|ReceiptParser|Capture)\.(\w+)\(/g)) {
        if (!['execute', 'requestAuthorization'].includes(m[1])) {
            assert(source.includes('func ' + m[1] + '('), 'missing method ' + m[1]);
        }
    }
    balanced(source);
}

test('YAML versions, sources, entitlements, privacy and release overrides', () => {
    const workflow = yaml.parse(read('codemagic.yaml')).workflows['life-os-p0-probe'];
    const ci = workflow.environment;
    const github = yaml.parse(read('.github/workflows/p0.yml')).on.workflow_dispatch.inputs;
    assert.equal(spec.options.deploymentTarget.iOS, '18.0');
    assert.equal(spec.settings.base.SWIFT_VERSION, '6.0');
    assert.equal(spec.options.xcodeVersion, '27.2');
    function checkBuild({environment, scripts}) {
        assert.equal(environment.xcode, 'latest');
        const preflight = scripts.findIndex(s => s.script.trim() === 'bash scripts/apple-check.sh');
        const build = scripts.findIndex(s => /\bxcodebuild\s+build\b/.test(s.script));
        assert(preflight >= 0 && preflight < build);
    }
    checkBuild(workflow);
    assert.throws(() => checkBuild({...workflow, environment: {...ci, xcode: '27.2'}}));
    assert.throws(() => checkBuild({...workflow, scripts: workflow.scripts.toReversed()}));
    for (const v of [ci.vars.MARKETING_VERSION, github.version.default, spec.settings.base.MARKETING_VERSION])
        assert.equal(v, '0.2.0');
    assert.deepEqual(Object.keys(spec.targets).sort(), ['LifeOSBase', 'LifeOSFull', 'LifeOSWidget']);
    const { LifeOSFull: full, LifeOSBase: base, LifeOSWidget: ext } = spec.targets;
    const usage = full.info.properties.NSHealthShareUsageDescription;
    for (const word of ['步数','活动能量','睡眠','锻炼分钟']) assert(usage.includes(word));
    assert(read('scripts/source.py').includes(usage));
    assert(!base.info.properties.NSHealthShareUsageDescription);
    assert(full.dependencies.some(d => d.target === 'LifeOSWidget' && d.embed));
    assert(!JSON.stringify(base.dependencies).match(/Widget|HealthKit/));
    for (const t of [full, base, ext]) {
        const ent = read(t.settings.base.CODE_SIGN_ENTITLEMENTS);
        assert.equal(ent.includes('com.apple.developer.healthkit'), t === full);
        assert.equal(ent.includes('com.apple.security.application-groups'), t !== base);
    }
    assert.throws(() => yaml.parse('target: 1\ntarget: 2'));
});

test('new manual sleep and activity share the daily entity protected from HealthKit', () => {
    const editor = read('src/app/Editor.swift');
    function checkDaily(source) {
        const call = source.match(/model\.db\.record\(route\.fact,[\s\S]*?\n\s*\}/)?.[0];
        assert(call?.includes('replacing: route.event'));
        assert(call.includes('daily: route.event == nil && (route.fact == .sleep || route.fact == .activity))'));
        assert(source.includes('fields["source"] = .string(route.draft == nil ? "manual"'));
    }
    checkDaily(editor);
    assert.throws(() => checkDaily(editor.replace('daily:', 'omitted:')));
    assert.throws(() => checkDaily(editor.replace('route.fact == .activity', 'route.fact == .expense')));
    assert(store.includes('if daily && event == nil'));
    assert(store.includes('previous.payload["source"]?.stringValue == "manual"'));
    assert(store.includes('throw JournalError.protectedEntry'));
});

for (const [target, specTarget] of Object.entries(spec.targets)) {
    test(target + ' conditional regions, local type visibility and entry point', () => {
        const flag = specTarget.settings.base.SWIFT_ACTIVE_COMPILATION_CONDITIONS.split(' ').at(-1);
        const sources = swift.filter(file => specTarget.sources.some(s => file.startsWith(s.path + '/')));
        const code = missing => sources.map(f => project(read(f), flag, missing)).join('\n');
        for (const file of sources) balanced(read(file));
        const actual = code();
        symbols(actual);
        assert.equal(actual.includes('import HealthKit'), target === 'LifeOSFull');
        assert.equal(actual.includes('import WidgetKit'), target !== 'LifeOSBase');
        assert.equal(actual.includes('import GRDB'), target !== 'LifeOSWidget');
        if (target === 'LifeOSFull') {
            for (const missing of ['HealthKit', 'WidgetKit']) {
                symbols(code(missing));
                assert(!code(missing).includes('import ' + missing));
            }
        }
        assert.throws(() => symbols(actual + '\nDay.notDeclared()'));
        assert.throws(() => symbols(actual + '\n@main struct Fault {}'));
        assert.throws(() => symbols(actual + '\nfunc broken() {'));
        assert.throws(() => symbols(actual.replace('enum Day {', 'enum LostDay {')));
    });
}

test('Metal entry point names and call shapes, availability and midnight guards', () => {
    const metal = read('src/app/Stock.metal');
    balanced(metal);
    for (const m of all.matchAll(/ShaderLibrary\.(\w+)\(/g))
        assert(metal.includes('[[ stitchable ]] half4 ' + m[1] + '('));
    assert(metal.includes('stock(float2 p, half4 ink)'));
    assert(metal.includes('pool(float2 p, SwiftUI::Layer layer, float2 touch, float t)'));
    assert(all.includes('if #available(iOS 26.0, *)'));
    assert(widget.includes('snapshot?.businessDate == day'));
    assert(widget.includes('entry(now), entry(midnight)'));
    assert(widget.includes('!applied.contains(command.commandId)'));
    assert(store.indexOf('try SnapshotStore.writeSnapshot(snapshot)') < store.indexOf('removeItem(at: url)'));
    balanced(read('scripts/JournalChecks.swift'));
    assert(widget.includes('Day.nextMidnight(now)'));
    assert(store.includes('guard heads.count <= 1 else'));
    assert(store.includes('== parents.sorted() else'));
    assert(!all.match(/\b(StoredSummary|SleepProbeResult|probeToken|todayDateKey)\b/));
});

const literals = [...store.matchAll(/"""([\s\S]*?)"""/g)].map(m => m[1].trim());
function sql(prefix) {
    const query = literals.find(s => s.startsWith(prefix));
    assert(query, prefix);
    return query;
}
function fixture() {
    const db = new DatabaseSync(':memory:');
    db.exec(sql('CREATE TABLE'));
    db.exec(store.match(/"(CREATE TABLE captures[^"]+)"/)[1]);
    db.exec("INSERT INTO sync_cursors VALUES('phone', 2), ('hub', 1)");
    return db;
}

test('actual GRDB query hides gaps, isolates forks, retires parents, orders seconds and milliseconds', () => {
    const db = fixture();
    const insert = db.prepare(sql('INSERT INTO events'));
    function add(id, seq, time, entity, parents = [], origin = 'phone', kind = 'sleep') {
        insert.run(id, origin, seq, entity, JSON.stringify(parents), kind,
            '2026-12-27T10:00:' + time + 'Z', 'UTC', '{"minutes":null}');
    }
    const ids = (entity = null, query = sql('WITH visible')) =>
        db.prepare(query).all({'?1':entity}).map(r => r.event_id);
    add('Z', 1, '01', 's1');
    add('B', 2, '01.001', 's2');
    add('C', 4, '01.001', 's1', ['Z']);
    assert.deepEqual(ids(), ['B', 'Z']);
    assert.notDeepEqual(ids(null, sql('WITH visible').replace(' AND e.origin_seq <= c.received_seq', '')), ids());
    add('A', 1, '01.000', 's1', [], 'hub');
    assert.deepEqual(ids('s1'), ['Z', 'A']);
    add('D', 3, '00', 's3');
    db.exec("UPDATE sync_cursors SET received_seq = 4 WHERE origin_id='phone'");
    assert.deepEqual(ids(), ['C','B','A','D']);
    add('E', 5, '02', 's1', ['C','A'], 'phone', 'resolve');
    db.exec("UPDATE sync_cursors SET received_seq = 5 WHERE origin_id='phone'");
    assert.deepEqual(ids('s1'), ['E']);
    assert.equal(db.prepare(sql('SELECT 1 FROM events child')).get(), undefined);
    add('X', 6, '03', 's1', ['B']);
    assert(db.prepare(sql('SELECT 1 FROM events child')).get());
    add('Y', 7, '04', 's4', ['Y']);
    assert(db.prepare(sql('WITH RECURSIVE ancestors')).get('["Y"]'));
    db.close();
});

test('actual capture SQL claims a draft once and rolls back failed claims', () => {
    const db = fixture();
    const claim = db.prepare(sql('UPDATE captures SET'));
    db.exec("INSERT INTO captures VALUES('a', X'01')");
    assert.throws(() => db.exec("INSERT INTO captures VALUES('a', NULL)"));
    db.exec('BEGIN');
    assert.equal(claim.run({'?1':'a'}).changes, 1);
    db.exec('ROLLBACK');
    assert.equal(claim.run({'?1':'a'}).changes, 1);
    assert.equal(claim.run({'?1':'a'}).changes, 0);
    assert(db.prepare(sql('SELECT 1 FROM captures')).get({'?1':'a'}));
    db.close();
});


test('frozen Hub accepts all ten P1 examples and keeps edit/void/resolve idempotent', async t => {
    const hubURL = new URL('../../hub/src/', import.meta.url);
    if (!existsSync(new URL('sync.mjs', hubURL))) return t.skip('sibling Hub unavailable');
    const { sync, validateEvent } = await import(new URL('sync.mjs', hubURL));
    const { Store } = await import(new URL('store.mjs', hubURL));
    const db = new Store(':memory:');
    t.after(() => db.db.close());
    const kinds = read('src/app/Journal.swift').split('var id:')[0].split('\n')
        .filter(line => line.trim().startsWith('case '))
        .flatMap(line => line.trim().slice(5).split(', '))
        .map(name => name.split(' = ').at(-1).replaceAll('"',''));
    const payloads = {
        smoke: {count: 1}, expense: {amount_cents: 1250}, sleep: {minutes: null},
        activity: {steps: 120, active_kcal: null, exercise_minutes: 2},
        mood: {score: 4}, screen: {minutes: 35}, 'life.event': {note: '小雨'},
        milestone: {note: 'test'}, 'rpg.profile': {level: 2, note: 'test'},
        'record.void': {voided_kind: 'smoke'}
    };
    assert.deepEqual(kinds, Object.keys(payloads));
    const events = kinds.map((kind,i) => ({
        event_id: 'e' + i, origin_id:'phone', origin_seq:i + 1,
        entity_id: kind === 'record.void' ? 'r0' : 'r' + i,
        parents: kind === 'record.void' ? ['e0'] : [], kind,
        occurred_at: '2026-12-27T16:15:00.001Z', timezone: 'Asia/Tokyo',
        payload: {business_date:'2026-12-27', ...payloads[kind]}
    }));
    function upload(batch) {
        return sync(db, {version:1, replica:'phone', have:{}, events:batch});
    }
    const batch = upload(events);
    assert.deepEqual(batch.response.events, events);
    assert.deepEqual(db.projection('r0').heads,['e9']);
    assert.equal(upload(events).changed,false);
    const edit = {...events[1], event_id:'edit', origin_seq:11, parents:['e1']};
    const fork = {...edit, event_id:'fork', origin_seq:12};
    upload([edit, fork]);
    assert.equal(db.projection('r1').conflict,true);
    const merged = {...fork, event_id:'merged', origin_seq:13, kind:'resolve', parents:['edit','fork'],
                    payload:{...fork.payload, resolved_kind:'expense'}};
    upload([merged]);
    assert.deepEqual(db.projection('r1').heads,['merged']);
    assert.throws(() => validateEvent({...merged, parents:['edit']}));
    assert.throws(() => validateEvent({...merged, business_date:'2026-12-27'}));
    assert.throws(() => validateEvent({...merged, payload:{note:'x'.repeat(16384)}}));
});

const day = '2026-12-28';
const account = (id, initial_cents, currency = 'CNY') => ({
    id, name:id, kind:'cash', currency, initial_cents, icon_key:'wallet', color_hex:'#000000',
    film_peeled:false, archived:false, sort_order:0
});
const entry = (id, type, amount, target, extra = {}) => ({
    id, type, amount_cents:amount, currency:'CNY', fx_rate_micros:1000000, base_cents:amount,
    account_id:'a', ...(target ? {target_account_id:target} : {}), business_date:day,
    category:'', merchant:'', note:'', source:'manual', voided:false, ...extra
});
const rule = {id:'r', direction:'expense', title:'test', amount_cents:100, currency:'CNY',
    account_id:'a', category:'', merchant:'', cadence:'everyNDays', interval_days:3,
    next_due_date:'2026-12-01', paused:false, remind_days_before:1};
const tables = {accounts:'account', ledger_entries:'entry', recurring_rules:'recurring', fx_rates:'fx'};
function stream() {
    const events = [];
    const versions = new Map();
    function add(table, payload) {
        const prefix = tables[table];
        const entity_id = prefix + ':' + (payload.id ?? payload.currency);
        const event_id = 'm' + (events.length + 1);
        const kind = payload.voided ? 'record.void' : 'ledger.' + prefix;
        const parent = versions.get(entity_id);
        events.push({event_id, origin_id:'phone', origin_seq:events.length + 1, entity_id,
            parents:parent ? [parent] : [], kind, occurred_at:day + 'T00:00:00Z', timezone:'UTC', payload});
        versions.set(entity_id, event_id);
    }
    return {add, events};
}
function migrated() {
    const db = fixture();
    db.exec('PRAGMA foreign_keys=ON');
    db.exec(sql('CREATE TABLE accounts'));
    return db;
}
function projectEvent(db, event) {
    const {event_id, origin_id, origin_seq, entity_id, parents, kind, occurred_at, timezone, payload} = event;
    const [prefix, id] = entity_id.split(':');
    const table = Object.keys(tables).find(t => tables[t] === prefix);
    const body = JSON.stringify(payload);
    db.prepare(sql('INSERT INTO events')).run(event_id, origin_id, origin_seq, entity_id,
        JSON.stringify(parents), kind, occurred_at, timezone, body);
    db.prepare('DELETE FROM ' + table + ' WHERE id=?').run(id);
    db.prepare('INSERT INTO ' + table + '(id,event_id,body) VALUES (?,?,?)').run(id, event_id, body);
    db.prepare('UPDATE sync_cursors SET received_seq=? WHERE origin_id=?').run(origin_seq,origin_id);
}

test('recursive app discovery includes the pure core and populated v2 survives actual v3 DDL', () => {
    const core = swift.filter(p => /^src\/app\/(Domain|Ledger)\//.test(p));
    assert(core.length >= 3);
    assert(!core.map(read).join('\n').match(/import (UIKit|SwiftUI|GRDB)|\b(Double|Float)\b/));
    assert(store.includes('registerMigration("v3_ledger_core")'));
    const db = fixture();
    db.exec("INSERT INTO meta VALUES('origin_id','phone'); INSERT INTO captures VALUES('pending',X'0102'),('done',NULL)");
    for (const [id, origin, seq] of [['p','phone',1],['q','phone',2],['h','hub',1]]) {
        db.prepare(sql('INSERT INTO events')).run(id,origin,seq,id,'[]','expense',day+'T12:00:00Z','UTC','{"amount_cents":123}');
    }
    const snapshot = () => ['meta','events','sync_cursors','captures'].map(t => db.prepare('SELECT * FROM '+t).all());
    const before = snapshot();
    db.exec('BEGIN;' + sql('CREATE TABLE accounts') + 'COMMIT;');
    assert.deepEqual(snapshot(),before);
    assert.equal(db.prepare(sql('WITH visible')).all({'?1':null}).length,3);
    for (const table of Object.keys(tables)) assert.equal(db.prepare('SELECT count(*) n FROM '+table).get().n,0);
    assert.equal(db.prepare('PRAGMA integrity_check').get().integrity_check,'ok');
    db.close();
});

function ledgerExamples() {
    const {add, events} = stream();
    add('accounts', account('a',10000));
    add('accounts', account('b',-2000));
    add('accounts', account('usd',50,'USD'));
    add('ledger_entries', entry('i','income',3000));
    add('ledger_entries', entry('e','expense',125));
    add('ledger_entries', entry('t','transfer',800,'b'));
    add('ledger_entries', entry('p','repayment',500,'b'));
    add('ledger_entries', entry('x','transfer',720,'usd',{target_cents:100,target_rate_micros:7200000}));
    add('ledger_entries', entry('v','expense',933));
    add('ledger_entries', entry('v','expense',933,null,{voided:true,voided_kind:'ledger.entry'}));
    add('recurring_rules',rule);
    add('recurring_rules',{...rule, paused:true, paused_since:'2026-12-01'});
    add('recurring_rules',{...rule, next_due_date:'2026-12-10'});
    add('fx_rates',{currency:'USD',rate_to_cny_micros:7200000,updated_at:day+'T00:00:00Z',source:'test'});
    return events;
}

test('SQLite legs conserve internal cash, isolate repayments, preserve FX and roll back bad writes', () => {
    const db = migrated();
    const events = ledgerExamples();
    for (const e of events) projectEvent(db,e);
    const balances = () => db.prepare(`SELECT a.id,initial_cents+coalesce(sum(delta_cents),0) balance
        FROM accounts a LEFT JOIN ledger_flows f ON f.account_id=a.id GROUP BY a.id ORDER BY a.id`)
        .all().map(r => [r.id,r.balance]);
    assert.deepEqual(balances(),[['a',10855],['b',-700],['usd',150]]);
    assert.deepEqual(db.prepare("SELECT sum(delta_cents) s FROM ledger_flows WHERE id IN ('t','p') GROUP BY id")
        .all().map(r => r.s),[0,0]);
    assert.deepEqual({...db.prepare('SELECT * FROM ledger_daily').get()},
        {business_date:day,count:2,income_cents:3000,expense_cents:125});
    assert.equal(db.prepare("SELECT * FROM ledger_daily WHERE business_date='2026-12-27'").get(),undefined);
    assert.deepEqual(db.prepare('PRAGMA foreign_key_check').all(),[]);
    const original = balances();
    for (const bad of [entry('t','transfer',1),entry('t','transfer',1,'a'),entry('t','expense',1,'b'),
        entry('t','income',-1),entry('t','income',0.5),entry('t','expense',1,null,{currency:'BAD'})]) {
        db.exec('BEGIN');
        assert.throws(() => projectEvent(db,{...events[5],event_id:'bad',origin_seq:15,payload:bad}),/constraint/i);
        db.exec('ROLLBACK');
        assert.deepEqual(balances(),original);
        assert.equal(db.prepare("SELECT received_seq FROM sync_cursors WHERE origin_id='phone'").get().received_seq,14);
        assert.equal(db.prepare("SELECT * FROM events WHERE event_id='bad'").get(),undefined);
    }
    db.close();
});

test('SQLite accepts all ten quotes, fixed-point reference rounds half up and rejects corrupt rates', () => {
    const db = migrated();
    const {add,events} = stream();
    const codes = ['CNY','USD','JPY','HKD','EUR','GBP','TWD','CAD','KRW','MYR'];
    const rates = [1000000,7200000,47000,920000,7600000,9100000,220000,5100000,5000,1600000];
    codes.forEach((currency,i) => add('fx_rates',{currency,rate_to_cny_micros:rates[i],source:'test',updated_at:day+'T00:00:00Z'}));
    for (const event of events) projectEvent(db,event);
    const converted = db.prepare('SELECT rate_to_cny_micros FROM fx_rates ORDER BY rowid').all()
        .map(r => Number((101n*BigInt(r.rate_to_cny_micros)+500000n)/1000000n));
    assert.deepEqual(converted,[101,727,5,93,768,919,22,515,1,162]);
    assert.throws(() => db.exec("UPDATE fx_rates SET body=json_set(body,'$.rate_to_cny_micros',0)"),/constraint/i);
    db.close();
});

test('persisted three-day pause/resume and 30/90 closing balances against SQLite calendar reference', () => {
    const db = migrated();
    const events = ledgerExamples();
    const curve = db.prepare(`WITH RECURSIVE days(i,d) AS (
        SELECT 0,'2026-12-01' UNION ALL SELECT i+1,date(d,'+1 day') FROM days WHERE i+1<?
    ) SELECT d,10000+sum(CASE WHEN paused=0 AND d>=next_due_date AND
        (julianday(d)-julianday(next_due_date))%interval_days=0 THEN
        CASE WHEN direction='income' THEN amount_cents ELSE -amount_cents END ELSE 0 END)
        OVER (ORDER BY d) balance FROM days CROSS JOIN recurring_rules ORDER BY d`);
    for (const e of events.slice(0,12)) projectEvent(db,e);
    assert(curve.all(30).every(r => r.balance===10000));
    projectEvent(db,events[12]);
    const short = curve.all(30), long = curve.all(90);
    assert.deepEqual(short,long.slice(0,30));
    assert.equal(long.length,90);
    assert.deepEqual([short[8],short[9],short[11],short[12],long.at(-1)].map(r=>r.balance),
        [10000,9900,9900,9800,7300]);
    assert.throws(() => db.exec("UPDATE recurring_rules SET body=json_set(body,'$.interval_days',0)"),/constraint/i);
    assert.throws(() => db.exec("UPDATE recurring_rules SET body=json_set(body,'$.paused',1)"),/constraint/i);
    db.close();
});

test('frozen sync-v1 ledger replay, exact nine fields, edits, void, invalid parent and unsafe amount', async t => {
    const hubURL = new URL('../../hub/src/',import.meta.url);
    if (!existsSync(new URL('sync.mjs',hubURL))) return t.skip('sibling Hub unavailable');
    const {sync,validateEvent} = await import(new URL('sync.mjs',hubURL));
    const {Store} = await import(new URL('store.mjs',hubURL));
    const streams = [ledgerExamples()];
    if (process.platform === 'darwin') {
        const {execFileSync} = await import('node:child_process');
        const {fileURLToPath} = await import('node:url');
        const executable = fileURLToPath(new URL('../build/preflight/journal-checks',import.meta.url));
        execFileSync('bash',['scripts/apple-check.sh'],{cwd:fileURLToPath(new URL('../',import.meta.url))});
        streams.push(JSON.parse(execFileSync(executable,['--ledger-events'],{encoding:'utf8'})));
    }
    for (const events of streams) {
        const db = new Store(':memory:');
        const local = migrated();
        t.after(() => { db.db.close(); local.close(); });
        const send = batch => sync(db,{version:1,replica:'phone',have:{},events:batch});
        for (const event of events) {
            assert.equal(Object.keys(event).length,9);
            validateEvent(event);
            projectEvent(local,event);
        }
        assert.deepEqual(send(events).response.events,events);
        assert.equal(send(events).changed,false);
        for (const e of events) if (e.parents.length) assert.equal(db.projection(e.entity_id).conflict,false);
        const first = events[0];
        assert.throws(() => validateEvent({...first,extra:1}));
        assert.throws(() => validateEvent({...first,payload:{amount_cents:2**53}}));
        assert.throws(() => send([{...first,event_id:'bad',origin_seq:events.length+1,parents:[events[1].event_id]}]));
        assert.throws(() => send([{...first,payload:{}}]));
        assert.deepEqual(send([]).response.events,events);
    }
});

test('widget v3 spend unification combines CNY base_cents with legacy spend safely and respects privateMode', () => {
    const engine = read('src/app/Ledger/LedgerEngine.swift');
    function checkWidgetSpend(storeSrc, engineSrc) {
        const daySpendBlock = engineSrc.match(/static func daySpend\([\s\S]*?\n    \}/)?.[0] ?? '';
        assert(storeSrc.includes('if !hidden {'));
        assert(storeSrc.includes('LedgerEngine.daySpend(legacy: legacy, entries: ledgerSnapshot().entries, day: day)'));
        assert(storeSrc.includes('todaySpendCents: spend'));
        assert(daySpendBlock.includes('static func daySpend(legacy: Int?, entries: [LedgerEntry], day: String) throws -> Int?'));
        assert(daySpendBlock.includes('Int(exactly: ledger.expenseCents)'));
        assert(daySpendBlock.includes('legacy.addingReportingOverflow(cents)'));
    }
    checkWidgetSpend(store, engine);
    assert.throws(() => checkWidgetSpend(store.replace('LedgerEngine.daySpend(', 'legacyOnly('), engine));
    assert.throws(() => checkWidgetSpend(store.replace('if !hidden {', 'if true {'), engine));
    assert.throws(() => checkWidgetSpend(store, engine.replace('Int(exactly: ledger.expenseCents)', 'Int(ledger.expenseCents)')));
    assert.throws(() => checkWidgetSpend(store, engine.replace('legacy.addingReportingOverflow(cents)', '(legacy + cents, false)')));

    // Verify SQLite ledger_daily excludes income/transfers/repayments/voided and sums CNY base_cents.
    const db = migrated();
    const {add, events} = stream();
    add('accounts', account('a', 10000));
    add('accounts', account('b', 0));
    add('accounts', account('usd', 1000, 'USD'));
    add('ledger_entries', entry('e1', 'expense', 1650));
    add('ledger_entries', entry('e2', 'expense', 1000, null, {
        account_id: 'usd', currency: 'USD', fx_rate_micros: 7200000, base_cents: 7200
    }));
    add('ledger_entries', entry('t1', 'transfer', 5000, 'b'));
    add('ledger_entries', entry('p1', 'repayment', 2000, 'b'));
    add('ledger_entries', entry('v1', 'expense', 999));
    add('ledger_entries', entry('v1', 'expense', 999, null, {voided: true, voided_kind: 'ledger.entry'}));
    add('ledger_entries', entry('i1', 'income', 50000, null, {business_date: '2026-12-27'}));
    for (const e of events) projectEvent(db, e);
    assert.equal(db.prepare('SELECT expense_cents FROM ledger_daily WHERE business_date=?').get(day).expense_cents, 8850);
    assert.equal(db.prepare("SELECT expense_cents FROM ledger_daily WHERE business_date='2026-12-27'").get().expense_cents, 0);
    assert.equal(db.prepare("SELECT * FROM ledger_daily WHERE business_date='2026-12-26'").get(), undefined);
    db.close();
});

test('partial projection deadlock protection keeps healthy accounts usable and isolates bad remote rows', () => {
    const engine = read('src/app/Ledger/LedgerEngine.swift');
    function checkResilience(engineSrc, storeSrc) {
        const validateBlock = engineSrc.match(/static func validate\(_ e: LedgerEntry[\s\S]*?\n    \}/)?.[0] ?? '';
        const balancesBlock = engineSrc.match(/static func balances\(_ book: LedgerSnapshot[\s\S]*?\n    \}/)?.[0] ?? '';
        const projBlock = engineSrc.match(/static func projection\(_ book: LedgerSnapshot[\s\S]*?\n    \}/)?.[0] ?? '';
        assert(validateBlock.includes('lookup[e.accountId] != nil'));
        assert(validateBlock.includes('e.targetAccountId.map({ lookup[$0] != nil }) ?? true'));
        assert(!balancesBlock.includes('try validate(e, accounts:'));
        assert(balancesBlock.includes('try legs(e, accounts: accounts)'));
        assert(projBlock.includes('guard let current = values[r.accountId] else { continue }'));
        assert(storeSrc.includes('refreshLedger(db, entity: entity, strict: false)'));
        assert(storeSrc.includes('private static func refreshLedger(_ db: Database, entity: String, strict: Bool = true)'));
    }
    checkResilience(engine, store);
    assert.throws(() => checkResilience(engine.replace('lookup[e.accountId] != nil', 'true'), store));
    assert.throws(() => checkResilience(engine.replace('try legs(e, accounts: accounts)', 'try validate(e, accounts: book.accounts)'), store));
    assert.throws(() => checkResilience(engine.replace('guard let current = values[r.accountId] else { continue }', ''), store));
    assert.throws(() => checkResilience(engine, store.replaceAll('strict: false', 'strict: true')));

    // SQLite runtime simulation: orphan entry on page 1 + corrupt remote row caught without rolling back healthy page;
    // then page 2 brings the missing account and its balance converges immediately.
    const db = migrated();
    const {add, events} = stream();
    add('accounts', account('a', 10000));
    add('ledger_entries', entry('orphan_repay', 'repayment', 1500, 'card'));
    add('ledger_entries', entry('healthy_exp', 'expense', 500));
    const page2 = stream();
    const cardAcc = account('card', -4500);

    db.exec('BEGIN');
    for (const e of events) projectEvent(db, e);
    let caughtBadRemote = false;
    try {
        db.prepare('INSERT INTO ledger_entries(id,event_id,body) VALUES (?,?,?)')
            .run('bad_remote', events[1].event_id, JSON.stringify(entry('bad_remote', 'expense', -10)));
    } catch {
        caughtBadRemote = true;
    }
    assert.equal(caughtBadRemote, true);
    db.exec('COMMIT');

    const balances = () => db.prepare(`SELECT a.id, initial_cents + coalesce(sum(delta_cents), 0) balance
        FROM accounts a LEFT JOIN ledger_flows f ON f.account_id = a.id GROUP BY a.id ORDER BY a.id`)
        .all().map(r => [r.id, r.balance]);
    assert.deepEqual(balances(), [['a', 8000]]);

    // Page 2 delivers the previously absent 'card' account; existing orphan_repay leg immediately applies.
    projectEvent(db, {
        event_id: 'm99', origin_id: 'phone', origin_seq: 4, entity_id: 'account:card',
        parents: [], kind: 'ledger.account', occurred_at: day + 'T00:00:00Z', timezone: 'UTC', payload: cardAcc
    });
    assert.deepEqual(balances(), [['a', 8000], ['card', -3000]]);
    db.close();
});

test('posted recurring entry stays editable/voidable after rule account moves while new links remain strict', () => {
    const wire = read('src/app/Ledger/LedgerWire.swift');
    function checkRecurringPostEdit(source) {
        assert(source.includes('let posted = old?.recurringRuleId == id && old?.type == e.type'));
        assert(source.includes('guard posted || book.rules.contains(where:'));
        assert(source.includes('!$0.voided && $0.recurringRuleId == id && $0.businessDate == e.businessDate'));
    }
    checkRecurringPostEdit(wire);
    assert.throws(() => checkRecurringPostEdit(wire.replace('posted || ', '')));
    assert.throws(() => checkRecurringPostEdit(wire.replace('&& old?.type == e.type', '')));
    assert.throws(() => checkRecurringPostEdit(wire.replace('!$0.voided && $0.recurringRuleId == id && $0.businessDate == e.businessDate', 'false')));
});

test('apple-check.sh locks macOS 15 target for Int128, keeps LF line endings and scans src/app recursively', () => {
    const raw = readFileSync(new URL('../scripts/apple-check.sh', import.meta.url), 'utf8');
    function checkScript(script) {
        assert(!script.includes('\r\n'), 'apple-check.sh must use LF line endings');
        assert(script.includes('-target "$(uname -m)-apple-macos15.0"'));
        assert(script.includes("find src/app -type f -name '*.swift' -print0"));
        assert(script.includes('src/app/Domain/*|src/app/Ledger/*'));
        assert(script.includes('xcrun --sdk iphoneos metal -mios-version-min=18.0 -c src/app/Stock.metal'));
        assert(script.includes('xcrun --sdk iphoneos metallib build/preflight/Stock.air'));
    }
    checkScript(raw);
    assert.throws(() => checkScript(raw.replace("iphoneos metallib", "missing")));
    assert.throws(() => checkScript(raw.replace('-target "$(uname -m)-apple-macos15.0"', '')));
    assert.throws(() => checkScript(raw.replaceAll('\n', '\r\n')));
    assert.throws(() => checkScript(raw.replace("find src/app -type f -name '*.swift' -print0", 'src/app/*.swift')));
});

test('M4 skyPool Metal shader preserves legacy kernels, covers all 9 weather modes and guards MSL syntax', () => {
    const metal = read('src/app/Stock.metal');
    function checkSkyPool(source) {
        balanced(source);
        assert(!source.includes('/*'), 'block comments break check-p1 balanced() scanner');
        const stripped = source.replace(/\/\/[^\n]*/g, '');
        assert(!/\b(double|vec2|vec3|vec4|mat2)\b|\bmod\s*\(/.test(stripped), 'GLSL/double tokens are invalid in MSL');
        assert(source.includes('[[ stitchable ]] half4 stock(float2 p, half4 ink)'));
        assert(source.includes('[[ stitchable ]] half4 pool(float2 p, SwiftUI::Layer layer, float2 touch, float t)'));
        assert(source.includes('[[ stitchable ]] half4 skyPool(float2 p, SwiftUI::Layer layer, float2 size, float2 touch, float rippleT, float time, float weatherCode, float darkMode)'));
        assert(source.includes('if (!rippleActive && !weatherActive)'));
        assert(source.includes('return layer.sample(p);'));
        const kinds = ['clearDay','clearNight','partlyCloudy','overcast','fog','lightRain','heavyRain','thunderstorm','snow'];
        const weather = read('src/app/Weather/WeatherService.swift');
        const effects = ['sunGlow','moonReflection','skyFbm','skyFbm','skyFbm','skyRainStreaks','skySurfaceRipples','flashPulse','skySnowLayer'];
        const branches = stripped.split(/\bmode == \d+\) \{/);
        assert.equal(branches.length, 10);
        for (let m = 0; m <= 8; m++) {
            assert(weather.includes('case .' + kinds[m] + ': ' + m));
            assert(branches[m+1].includes(effects[m]), kinds[m]);
            assert(source.includes(`mode == ${m}`), `missing weather branch mode == ${m}`);
        }
        for (const [, a, b] of stripped.matchAll(/smoothstep\((-?[\d.]+),\s*(-?[\d.]+),/g)) {
            assert(Number(a) < Number(b), 'undefined smoothstep interval');
        }
        assert(stripped.includes('weatherCode >= 0.0 && weatherCode <= 8.0 && weatherCode == floor(weatherCode)'));
        assert(stripped.includes('size.x <= 1.0 || size.y <= 1.0'));
        assert(stripped.includes('fmod(max(time, 0.0), 3600.0)'));
        assert(stripped.includes('totalDisp *= (3.8 / dispLen)'));
        assert(stripped.includes('totalDisp *= (3.8 / dLen)'));
        assert(stripped.includes('clamp(rgb, half3(0.0), half3(base.a)), base.a'));
        assert(read('src/app/PoolCalendar.swift').includes('maxSampleOffset: CGSize(width: 4, height: 4)'));
        assert(!/\b(?:float|float2|float3)\s+(?:local|constant|device|thread|kernel|fragment|vertex)\b/.test(stripped));
        assert(source.includes('half3(base.a)'));
        assert(source.includes('if (dispLen > 3.8)'));
    }
    checkSkyPool(metal);
    for (const token of ['mode == 8', 'totalDisp *= (3.8 / dispLen)', 'half3(base.a)', 'size.y <= 1.0']) {
        assert.throws(() => checkSkyPool(metal.replaceAll(token, 'broken')));
    }
    assert.throws(() => checkSkyPool(metal.replace('smoothstep(0.0, 0.95,', 'smoothstep(0.95, 0.0,')));
    assert.throws(() => checkSkyPool(metal.replace('skyPool(', 'skyRenamed(')));
    assert.throws(() => checkSkyPool(metal.replace('[[ stitchable ]] half4 pool(', 'half4 pool(')));
    assert.throws(() => checkSkyPool(metal.replace('if (!rippleActive && !weatherActive)', 'if (false)')));
    assert.throws(() => checkSkyPool(metal.replace('mode == 7', 'mode == 99')));
    assert.throws(() => checkSkyPool(metal + '\nfloat bad(double x) { return vec2(x).x; }\n'));
});

const journalChecks = read('scripts/JournalChecks.swift');
const ocr = read('src/app/ReceiptParser.swift');
const csv = read('src/app/Import/BillCSVImporter.swift');
const backup = read('src/app/Import/LedgerBackupService.swift');
const ai = read('src/app/AI/AILedgerEngine.swift');

function requireWithMutations(source, tokens) {
    function verify(code) {
        for (const token of tokens) assert(code.includes(token), token);
    }
    verify(source);
    for (const token of tokens) assert.throws(() => verify(source.replaceAll(token, 'broken')));
}

test('macOS journal-checks includes live engines without views, the app database or test bypass', () => {
    const script = read('scripts/apple-check.sh');
    const core = [ocr, csv, backup, ai, ...swift.filter(p => p.includes('/Ledger/')).map(read)].join('\n');
    function verify(sh, source) {
        assert(!/\b(?:LedgerFormat|ProbeStore|SwiftUI|UIKit|GRDB)\b/.test(source.replace(/^\s*\/\/.*$/gm, '')));
        const paths = sh.match(/(src\/app\/Domain\/\*.*)\) core\+=/)?.[1].split('|');
        for (const part of ['Domain/*','Ledger/*','AI/*','Import/*','ReceiptParser.swift','SleepProbe.swift']) {
            assert(paths.includes('src/app/' + part), part);
        }
        assert.match(sh, /"\$\{core\[@\]\}" scripts\/JournalChecks.swift/);
        assert.match(sh, /\nbuild\/preflight\/journal-checks\s*$/);
    }
    verify(script, core);
    assert.throws(() => verify(script.replace('src/app/AI/*',''), core));
    assert.throws(() => verify(script, core + '\nimport UIKit'));
    requireWithMutations(journalChecks,['try checkCaptureAndHealth()','try checkCSV()','try checkBackup()','try checkAssistant()']);
    assert.doesNotMatch(journalChecks, /\b(?:AIKeychainStore|URLSession|ProbeStore)\b/);
});

test('M2 receipt and screen time patterns, confidence gates and atomic v3 capture', () => {
    function verify(source) {
        const labels = source.match(/explicitPaidLabels: \[String\] = \[([\s\S]*?)\]/)[1];
        const paid = [...labels.matchAll(/"([^"]+)"/g)].map(m => m[1]).join('|');
        const regex = new RegExp(source.match(/let pattern = #"(.*?)"#/)[1].replace('\\#(paid)', paid), 'i');
        for (const [text, amount] of [['实付 1,234.50','1,234.50'], ['实际支付16.5','16.5'], ['付款金额 8','8']]) {
            assert.equal(regex.exec(text)?.[1], amount);
        }
        assert(!regex.test('实付 ¥1.234'));
        const time = new RegExp(JSON.parse(source.match(/let pattern = ("[^\n]*小时[^\n]*")/)[1]), 'i');
        assert.deepEqual(time.exec('Bilibili 2小时15分钟').slice(1,3), ['2','15']);
        assert.equal(time.exec('League 35分钟')[3], '35');
    }
    verify(ocr);
    assert.throws(() => verify(ocr.replaceAll('实付','错标')));
    requireWithMutations(ocr,['划线价','优惠','退款','calibrated < 0.72','refundOrIncome || ambiguous',
                              'uniqueTotals.count > 1','totalMinutes == nil','appMinutesMap','uncertainSummary || inconsistent']);
    requireWithMutations(read('src/app/Capture.swift'),['ProbeStore.shared.saveCapture(priced, draft: claim)','fields["top_apps"]']);
    requireWithMutations(store,['payload: fields, capture: draft, ledgerChange: change','guard time >= last']);
    requireWithMutations(read('src/app/ProbeIntent.swift'), ['Day.allowsYesterday(now)', '(1...1440).contains(minutes)',
        'LedgerText.parseCents(String(amountYuan))', 'guard matches.count == 1', 'catch JournalError.duplicate']);
    const health = read('src/app/SleepProbe.swift');
    requireWithMutations(health,['deep_minutes','core_minutes','rem_minutes','awake_minutes','bedtime','wake_time',
        'steps','exercise_minutes','active_kcal','stand_hours','distance_meters','latest_hr','resting_hr'].map(k => '"'+k+'"'));
    assert(!health.includes('standMinutes / 60'));
});

test('M3 CSV cross-encoding fixture, transaction and fallback identities, integer bounds', () => {
    const base64 = journalChecks.match(/let gb = Data\(base64Encoded: "([^"]+)"/)[1];
    const bytes = Buffer.from(base64, 'base64');
    const decoded = new TextDecoder('gb18030', {fatal:true}).decode(bytes);
    assert(decoded.includes('交易时间,交易分类') && decoded.includes('瑞幸咖啡,支出,16.50'));
    assert.throws(() => new TextDecoder('utf8', {fatal:true}).decode(bytes));
    const decimal = read('src/app/Ledger/LedgerText.swift').match(/range\(of: #"(.*?)"#/)[1];
    const amount = new RegExp(decimal.replace('\\z', '$'));
    for (const s of ['0.01','1,234.5','90071992547409.91']) assert(amount.test(s));
    for (const s of ['1e3','2.001','1,,3','1,00','-1','1234567890123456']) assert(!amount.test(s));
    requireWithMutations(csv,['bytes.starts(with: [0xEF, 0xBB, 0xBF])','GB_18030_2000','|tx|','|row|',
        'existingEntryIds.contains(entryId) || seenInFileIds.contains(entryId)',
        'existingIds.contains(row.id)','guard !inQuotes','isRepay ? .repayment : .transfer',
        'try LedgerEngine.add(totalExpenseCents']);
});

test('M3 SHA-256, single restore transaction and SQLite rollback on a late broken entry', () => {
    requireWithMutations(backup,['SHA256.hash(data: data)','checksumVerified = actualHash == envelope.checksumSHA256.lowercased()',
        'guard report.checksumVerified','guard report.isValid','try atomic.applyRestore','values.isExcludedFromBackup = true']);
    assert(!backup.includes('repository.save('));
    assert.match(store, /func applyRestore[^{]+\{\s*try dbPool.write \{ db in\s*guard try Self.snapshot\(db\) == expected[\s\S]*try insertLocalEvent\(db,/);
    const db = migrated();
    const {add, events} = stream();
    add('accounts',account('a',400));
    add('accounts',account('a',500));
    add('ledger_entries',entry('invalid','expense',-10));
    projectEvent(db, events[0]);
    const snapshot = () => ['accounts','events','ledger_entries','sync_cursors'].map(t=>db.prepare('SELECT * FROM '+t).all());
    const before = snapshot();
    db.exec('BEGIN');
    projectEvent(db, events[1]);
    assert.throws(() => projectEvent(db, events[2]), /constraint/i);
    db.exec('ROLLBACK');
    assert.deepEqual(snapshot(),before);
    db.close();
});

test('M3 all four AI tools match local handlers and block unsafe endpoints and silent writes', () => {
    for (const tool of ['query_spending','search_entries','add_ledger_entry','inspect_upcoming_recurring']) {
        requireWithMutations(ai,['name: "' + tool + '"','case "' + tool + '":']);
        assert(journalChecks.includes('"' + tool + '"'));
    }
    assert.match(ai, /willPerformHTTPRedirection[^{]+\{\s*nil\s*\}/);
    requireWithMutations(ai,['LedgerEngine.spending(snapshot.entries)','try LedgerEngine.totals(expenses)',
        'delegate: AINoRedirect()', 'octets.count == 4','(16...31).contains(octets[1])','parsed.user == nil',
        'scheme == "http" && !isPrivateLANHost(host)','autoCommitConfirmed: false',
        'guard !action.dismissed','priced == action.entry']);
});
