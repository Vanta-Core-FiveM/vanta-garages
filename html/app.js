// vanta-garages page: the list of vehicles in a garage or depot. It only shows what the server sent and asks
// the server to take a vehicle out or locate one; the server decides.
(() => {
    const IN_GAME = typeof GetParentResourceName === 'function';
    const $ = (id) => document.getElementById(id);
    const post = (name, data) => IN_GAME
        ? fetch(`https://${GetParentResourceName()}/${name}`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(data || {}) }).then((r) => r.json()).catch(() => ({}))
        : Promise.resolve(window.GaragePreview ? window.GaragePreview(name, data) : {});

    // everything shown comes from the database or players, so it is escaped
    const esc = (v) => String(v ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
    const num = (v) => Math.max(0, Math.min(100, Math.round(Number(v) || 0)));
    const money = (v) => '$' + (Number(v) || 0).toLocaleString('en-US');

    const ICONS = {
        garage: '<path d="M3 21V9l9-6 9 6v12"/><path d="M7 21v-8h10v8"/><path d="M7 17h10"/>',
        depot: '<path d="M3 21h18"/><path d="M5 21V8l7-4 7 4v13"/><path d="M9 21v-6h6v6"/>',
        pin: '<path d="M12 21s-7-6.2-7-11a7 7 0 0 1 14 0c0 4.8-7 11-7 11Z"/><circle cx="12" cy="10" r="2.5"/>',
    };
    const svg = (n) => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">${ICONS[n]}</svg>`;
    const STATES = { garage: 'Parked', out: 'Out', depot: 'Depot', seized: 'Seized' };
    const KINDS = { public: 'Garage', job: 'Job garage', gang: 'Gang garage', house: 'House garage', depot: 'Depot' };

    let data = null;
    let busy = false;

    function meter(label, value) {
        const v = num(value);
        const tone = v < 25 ? ' v-meter--danger' : v < 50 ? ' v-meter--warn' : '';
        return `<div class="bar"><small>${label}<b>${v}%</b></small><div class="v-meter${tone}"><span style="width:${v}%"></span></div></div>`;
    }

    function render() {
        if (!data) return;
        const depot = data.type === 'depot';
        $('icon').innerHTML = svg(depot ? 'depot' : 'garage');
        $('kind').textContent = KINDS[data.type] || 'Garage';
        $('label').textContent = data.label || '';
        const q = $('search').value.trim().toLowerCase();
        const list = (data.vehicles || []).filter((v) => !q || `${v.brand} ${v.name} ${v.plate}`.toLowerCase().includes(q));
        $('list').innerHTML = list.length ? list.map((v, i) => {
            const state = STATES[v.state] ? v.state : 'garage';
            let action = '';
            if (v.canTake) {
                const text = depot && v.price > 0 ? `Pay ${money(v.price)}` : 'Take out';
                action = `<button type="button" class="v-btn v-btn--primary" data-take="${i}">${esc(text)}</button>`;
            } else if (state === 'out' && v.mine) {
                action = `<button type="button" class="v-btn" data-locate="${i}" title="Mark on map">${svg('pin')}Locate</button>`;
            } else {
                action = '<button type="button" class="v-btn" disabled>Take out</button>';
            }
            return `<div class="car">
                <div class="car__name"><strong>${esc(v.name)}</strong><span class="car__brand">${esc(v.brand)}</span><span class="car__plate">${esc(v.plate)}</span></div>
                <div class="car__side"><span class="v-chip chip--${state}">${STATES[state]}</span>${action}</div>
                <div class="car__bars">${meter('Fuel', v.fuel)}${meter('Engine', v.engine)}${meter('Body', v.body)}</div>
            </div>`;
        }).join('') : '<div class="empty">No vehicles here</div>';
        const shown = list.filter((v) => v.canTake).length;
        $('foot').textContent = depot
            ? 'Depot fees are paid from cash first, then the bank.'
            : `${shown} of ${(data.vehicles || []).length} ready to take out · Esc to close`;
        render.visible = list; // the buttons refer to positions in this filtered list
    }

    function open(d) {
        data = d;
        busy = false;
        $('search').value = '';
        render();
        $('garage').classList.remove('is-hidden');
    }

    function close(tell) {
        $('garage').classList.add('is-hidden');
        data = null;
        if (tell) post('close');
    }

    document.addEventListener('click', (e) => {
        if (e.target.closest('[data-close]')) return close(true);
        const take = e.target.closest('[data-take]');
        if (take && !busy) {
            const v = render.visible[Number(take.dataset.take)];
            if (!v) return;
            busy = true;
            take.disabled = true;
            post('takeOut', { plate: v.plate }).then((r) => {
                busy = false;
                if (!r || !r.ok) take.disabled = false;
            });
            return;
        }
        const loc = e.target.closest('[data-locate]');
        if (loc) {
            const v = render.visible[Number(loc.dataset.locate)];
            if (v) post('locate', { plate: v.plate });
        }
    });

    $('search').addEventListener('input', render);
    window.addEventListener('keydown', (e) => {
        if (e.key === 'Escape' && data) close(true);
    });

    window.addEventListener('message', (e) => {
        const d = e.data || {};
        if (d.action === 'open' && d.data) open(d.data);
        if (d.action === 'close') close(false);
    });

    if (IN_GAME) {
        post('vantaAccent').then((d) => { if (d && /^#[0-9a-f]{3,8}$/i.test(d.accent || '')) document.documentElement.style.setProperty('--v-accent', d.accent); });
    } else {
        // Browser preview with sample data (?depot for the depot view)
        document.body.style.background = 'radial-gradient(ellipse at 60% 40%, #64748b, #1e293b 60%, #0f172a)';
        const depot = location.search.includes('depot');
        const vehicles = depot ? [
            { plate: 'VNT 4821', name: 'Sultan', brand: 'Karin', state: 'depot', fuel: 34, engine: 61, body: 48, price: 500, canTake: true, mine: true },
            { plate: '81KQZ204', name: 'Bison', brand: 'Bravado', state: 'depot', fuel: 80, engine: 100, body: 92, price: 1250, canTake: true, mine: true },
        ] : [
            { plate: 'VNT 4821', name: 'Sultan', brand: 'Karin', state: 'garage', fuel: 72, engine: 96, body: 88, price: 0, canTake: true, mine: true },
            { plate: '12ABC345', name: 'Elegy Retro Custom', brand: 'Annis', state: 'garage', fuel: 18, engine: 42, body: 23, price: 0, canTake: true, mine: true },
            { plate: '<b>XSS</b>', name: 'Panto', brand: 'Benefactor', state: 'out', fuel: 55, engine: 100, body: 100, price: 0, canTake: false, mine: true },
            { plate: 'LSPD 001', name: 'Police Cruiser', brand: 'Vapid', state: 'seized', fuel: 90, engine: 100, body: 100, price: 0, canTake: false, mine: true },
        ];
        window.GaragePreview = (name, d) => {
            console.log('[preview]', name, d);
            if (name === 'takeOut') return { ok: true };
            if (name === 'close') setTimeout(() => window.postMessage({ action: 'open', data: preview }, '*'), 800);
            return {};
        };
        const preview = { name: depot ? 'depotLot' : 'pillboxgarage', label: depot ? 'Depot Lot' : 'Pillbox Garage Parking', type: depot ? 'depot' : 'public', vehicles };
        window.postMessage({ action: 'open', data: preview }, '*');
    }
})();
