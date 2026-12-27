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
    return readdirSync(new URL('../' + root, import.meta.url)).map(file => root + file);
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
