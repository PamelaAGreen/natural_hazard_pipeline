/* Map logic. Layers, measures, bands, colors and labels come from config.js;
   nothing about the data is hard-coded here. The towns' shares, ratios and
   percentages are computed in the lake (transform 64): this file colors and
   prints them. */
(function () {
  'use strict';

  const C = CONFIG;
  const $ = (id) => document.getElementById(id);

  const state = { band: C.defaultBand, metric: C.defaultMetric };
  let map = null;
  let towns = null;            // Map: unit_id -> attributes, read once from the zoom-7 tiles
  let notAssigned = null;      // the not-assigned file, summed (null until loaded)
  let notAssignedFailed = false;
  let current = null;          // the last computed classes, used by the legend and the ranked list

  // ---------------------------------------------------------------- errors
  // Failures are shown in the panel and logged. Nothing is swallowed.
  function showError(message, err) {
    console.error(message, err || '');
    const box = $('status');
    box.hidden = false;
    box.textContent = message;
  }
  window.addEventListener('error', (e) => showError('Script error: ' + e.message));
  window.addEventListener('unhandledrejection', (e) => {
    showError('Failed: ' + ((e.reason && e.reason.message) || e.reason), e.reason);
  });

  // ------------------------------------------------------------ formatting
  const sig3 = (x) => String(parseFloat(x.toPrecision(3)));
  const FORMATS = {
    int: (v) => Math.round(Number(v)).toLocaleString('en-US'),
    usd: (v) => {
      const n = Number(v), a = Math.abs(n);
      if (a >= 1e9) return '$' + sig3(n / 1e9) + 'B';
      if (a >= 1e6) return '$' + sig3(n / 1e6) + 'M';
      if (a >= 1e3) return '$' + sig3(n / 1e3) + 'K';
      return '$' + Math.round(n);
    },
    pct1: (v) => Number(v).toFixed(1) + '%',
    pct1s: (v) => {
      const n = Number(v);
      return (n > 0 ? '+' : n < 0 ? '\u2212' : '') + Math.abs(n).toFixed(1) + '%';
    },
    ratio1: (v) => Number(v).toFixed(1),
  };

  // Whole numbers and whole dollars, for popups
  const FORMATS_FULL = {
    int: (v) => Math.round(Number(v)).toLocaleString('en-US'),
    usd: (v) => '$' + Math.round(Number(v)).toLocaleString('en-US'),
  };

  const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  function dateText(iso) {
    const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(String(iso));
    return m ? Number(m[3]) + ' ' + MONTHS[Number(m[2]) - 1] + ' ' + m[1] : String(iso);
  }

  // {ref_date}, {first_date}, {since_year} and {since} in config texts: the
  // dates come from the not-assigned file, so until it has loaded (or if it
  // fails) a plain phrase stands in for each
  function tokens() {
    const na = notAssigned;
    return {
      ref_date: na && na.refDate ? dateText(na.refDate) : 'the reference date',
      first_date: na && na.firstDate ? dateText(na.firstDate) : 'the first date',
      since_year: na && na.sinceYear ? String(na.sinceYear) : 'the first year',
      since: na && na.sinceYear ? String(na.sinceYear) : 'the first year',
    };
  }
  const fill = (text) => text.replace(/\{(ref_date|first_date|since_year|since)\}/g, (_, k) => tokens()[k]);

  const bandById = (id) => C.bands.find((b) => b.id === id);
  const metricById = (id) => C.metrics.find((m) => m.id === id);
  const metricColumn = (metric, band) =>
    (metric.kind === 'band' ? metric.columnTemplate.replace('{band}', band.suffix) : metric.column);
  // A value in a town's attributes; null when the tile leaves it out (the lake has NULL)
  const valueOf = (props, col) => (props[col] === undefined || props[col] === null ? null : Number(props[col]));

  // -------------------------------------------- tile attributes (no geometry)
  // The class breaks must come from every town, not only the ones on screen,
  // so the towns tiles at the lowest zoom are read once and their attributes
  // decoded. This is a minimal Mapbox Vector Tile reader: it reads layer names,
  // keys, values and each feature's tags, and skips the geometry.
  function Reader(buf) { this.buf = buf; this.pos = 0; }
  Reader.prototype.varint = function () {
    let result = 0, mul = 1, b;
    do {
      b = this.buf[this.pos++];
      result += (b & 0x7f) * mul;
      mul *= 128;
    } while (b & 0x80);
    return result;
  };
  Reader.prototype.skip = function (wireType) {
    if (wireType === 0) this.varint();
    else if (wireType === 1) this.pos += 8;
    else if (wireType === 2) { const n = this.varint(); this.pos += n; }
    else if (wireType === 5) this.pos += 4;
    else throw new Error('Unsupported protobuf wire type ' + wireType);
  };

  const utf8 = (buf, s, e) => new TextDecoder().decode(buf.subarray(s, e));

  function readValue(buf, s, e) {
    const r = new Reader(buf);
    r.pos = s;
    let value = null;
    while (r.pos < e) {
      const tag = r.varint(), field = tag >> 3, wt = tag & 7;
      if (field === 1 && wt === 2) { const n = r.varint(); value = utf8(buf, r.pos, r.pos + n); r.pos += n; }
      else if (field === 2 && wt === 5) { value = new DataView(buf.buffer, buf.byteOffset + r.pos, 4).getFloat32(0, true); r.pos += 4; }
      else if (field === 3 && wt === 1) { value = new DataView(buf.buffer, buf.byteOffset + r.pos, 8).getFloat64(0, true); r.pos += 8; }
      else if ((field === 4 || field === 5) && wt === 0) value = r.varint();
      else if (field === 6 && wt === 0) { const n = r.varint(); value = n % 2 ? -(n + 1) / 2 : n / 2; }
      else if (field === 7 && wt === 0) value = r.varint() !== 0;
      else r.skip(wt);
    }
    return value;
  }

  function readFeatureTags(buf, s, e) {
    const r = new Reader(buf);
    r.pos = s;
    const tags = [];
    while (r.pos < e) {
      const tag = r.varint(), field = tag >> 3, wt = tag & 7;
      if (field === 2 && wt === 2) {
        const n = r.varint();
        const end = r.pos + n;
        while (r.pos < end) tags.push(r.varint());
      } else r.skip(wt);
    }
    return tags;
  }

  function readLayer(buf, s, e, layerName, out) {
    const r = new Reader(buf);
    r.pos = s;
    let name = '';
    const keys = [], values = [], features = [];
    while (r.pos < e) {
      const tag = r.varint(), field = tag >> 3, wt = tag & 7;
      if (wt !== 2) { r.skip(wt); continue; }
      const n = r.varint(), start = r.pos;
      r.pos += n;
      if (field === 1) name = utf8(buf, start, start + n);
      else if (field === 3) keys.push(utf8(buf, start, start + n));
      else if (field === 4) values.push(readValue(buf, start, start + n));
      else if (field === 2) features.push(readFeatureTags(buf, start, start + n));
    }
    if (name !== layerName) return;
    for (const tags of features) {
      const props = {};
      for (let i = 0; i + 1 < tags.length; i += 2) props[keys[tags[i]]] = values[tags[i + 1]];
      out.push(props);
    }
  }

  function decodeTileAttributes(arrayBuffer, layerName) {
    const buf = new Uint8Array(arrayBuffer);
    const r = new Reader(buf);
    const out = [];
    while (r.pos < buf.length) {
      const tag = r.varint(), field = tag >> 3, wt = tag & 7;
      if (field === 3 && wt === 2) {
        const n = r.varint(), start = r.pos;
        r.pos += n;
        readLayer(buf, start, start + n, layerName, out);
      } else r.skip(wt);
    }
    return out;
  }


  function tileRange(header, z) {
    const n = Math.pow(2, z);
    const clamp = (v) => Math.min(n - 1, Math.max(0, v));
    const xOf = (lon) => clamp(Math.floor((lon + 180) / 360 * n));
    const yOf = (lat) => {
      const r = lat * Math.PI / 180;
      return clamp(Math.floor((1 - Math.log(Math.tan(r) + 1 / Math.cos(r)) / Math.PI) / 2 * n));
    };
    return { x0: xOf(header.minLon), x1: xOf(header.maxLon), y0: yOf(header.maxLat), y1: yOf(header.minLat) };
  }

  async function loadTowns(pm, layerName) {
    const header = await pm.getHeader();
    const z = Math.max(header.minZoom, C.choropleth.statsZoom);
    const range = tileRange(header, z);
    const jobs = [];
    for (let x = range.x0; x <= range.x1; x++) {
      for (let y = range.y0; y <= range.y1; y++) {
        jobs.push(pm.getZxy(z, x, y).then((tile) => (tile ? decodeTileAttributes(tile.data, layerName) : [])));
      }
    }
    const byTown = new Map();
    for (const props of (await Promise.all(jobs)).flat()) {
      if (!byTown.has(props.unit_id)) byTown.set(props.unit_id, props);
    }
    if (!byTown.size) throw new Error('No town attributes found in ' + C.sources.towns.url);
    return byTown;
  }

  async function loadNotAssigned() {
    const response = await fetch(C.notAssigned.url);
    if (!response.ok) throw new Error(C.notAssigned.url + ': HTTP ' + response.status);
    const rows = await response.json();
    const sum = (key) => rows.reduce((s, r) => s + (Number(r[key]) || 0), 0);
    notAssigned = {
      rows,
      claims_all: sum('claims_all'), paid_all: sum('paid_all'),
      policies_first: sum('policies_first'), policies_ref: sum('policies_ref'),
      refDate: rows.length ? rows[0].ref_date : null,
      firstDate: rows.length ? rows[0].first_date : null,
      sinceYear: rows.length ? rows[0].since_year : null,
    };
  }

  // ------------------------------------------------------ values and classes
  function quantile(sorted, q) {
    const idx = (sorted.length - 1) * q;
    const lo = Math.floor(idx), hi = Math.ceil(idx);
    return sorted[lo] + (sorted[hi] - sorted[lo]) * (idx - lo);
  }
  const roundSig = (x, digits) => {
    const p = Math.pow(10, Math.floor(Math.log10(x)) - (digits - 1));
    return Math.round(x / p) * p;
  };

  // Quantile breaks of the non-zero values, rounded to 2 significant digits.
  // Fewer than the wanted classes when the data has too few distinct values.
  function computeBreaks(values, nClasses, format) {
    const positive = values.filter((v) => v > 0).sort((a, b) => a - b);
    if (!positive.length) return [];
    const min = positive[0], max = positive[positive.length - 1];
    const breaks = [];
    for (let i = 1; i < nClasses; i++) {
      let b = roundSig(quantile(positive, i / nClasses), 2);
      if (format === 'int') b = Math.max(1, Math.round(b));
      if (b > min && b <= max && (!breaks.length || b > breaks[breaks.length - 1])) breaks.push(b);
    }
    return breaks;
  }

  // k colors from the palette, spread evenly from light to dark
  function pickColors(palette, k) {
    if (k === 1) return [palette[palette.length - 1]];
    return Array.from({ length: k }, (_, j) => palette[Math.round(j * (palette.length - 1) / (k - 1))]);
  }

  // The classes of a measure: the breaks and the colors (and, for a fixed
  // measure, the labels). Quantile breaks of a band measure come from the
  // basis band, so the three bands share colors for the same amount.
  function classesFor(metric) {
    const ch = C.choropleth;
    if (metric.method === 'fixed') {
      return { breaks: metric.breaks, colors: metric.palette || ch.palette, labels: metric.labels };
    }
    const band = metric.kind === 'band' ? bandById(ch.basisBand) : null;
    const col = metricColumn(metric, band);
    const values = Array.from(towns.values()).map((p) => valueOf(p, col)).filter((v) => v !== null);
    const breaks = computeBreaks(values, ch.classes, metric.format);
    return { breaks, colors: pickColors(ch.palette, breaks.length + 1), labels: null };
  }

  // ------------------------------------------------------------ expressions
  // A town with no value (the column is left out of its tile) is grey, hatched
  // when the measure has a "missing" text; 0 is "None" when the measure says so.
  function colorExpression(metric, col, cls) {
    const ch = C.choropleth;
    const v = ['to-number', ['get', col], 0];
    const classed = cls.breaks.length
      ? ['step', v, cls.colors[0]].concat(cls.breaks.flatMap((b, i) => [b, cls.colors[i + 1]]))
      : cls.colors[0];
    const missing = metric.missing ? ch.noValueColor : ch.noneColor;
    const body = metric.zeroIsNone ? ['case', ['<=', v, 0], ch.noneColor, classed] : classed;
    return ['case', ['!', ['has', col]], missing, body];
  }

  const hatchFilter = (metric, col) =>
    (metric.missing ? ['!', ['has', col]] : ['==', ['get', 'unit_id'], '']);

  // ------------------------------------------------------------------ icons
  // The pattern drawn over a town with no value: diagonal lines, seamless
  function drawHatch(h) {
    const s = h.size;
    const canvas = document.createElement('canvas');
    canvas.width = canvas.height = s;
    const ctx = canvas.getContext('2d');
    ctx.strokeStyle = h.color;
    ctx.lineWidth = h.width;
    ctx.beginPath();
    ctx.moveTo(0, s); ctx.lineTo(s, 0);
    ctx.moveTo(-s / 2, s / 2); ctx.lineTo(s / 2, -s / 2);
    ctx.moveTo(s / 2, s * 1.5); ctx.lineTo(s * 1.5, s / 2);
    ctx.stroke();
    return ctx.getImageData(0, 0, s, s);
  }

  // ------------------------------------------------------------------ layers
  function firstLabelLayerId() {
    const layer = map.getStyle().layers.find((l) => l.type === 'symbol' && l.layout && l.layout['text-field']);
    return layer ? layer.id : undefined;
  }

  function addOverlay(overlay, beforeLabels) {
    const visible = overlay.defaultOn ? 'visible' : 'none';
    for (const spec of overlay.layers) {
      map.addLayer(
        Object.assign({}, spec, {
          source: overlay.source,
          layout: Object.assign({}, spec.layout, { visibility: visible }),
        }),
        overlay.belowLabels ? beforeLabels : undefined
      );
    }
  }

  function addMapLayers(sourceUrls) {
    for (const id of Object.keys(C.sources)) {
      map.addSource(id, { type: 'vector', url: 'pmtiles://' + sourceUrls[id] });
    }
    map.addImage('hatch', drawHatch(C.choropleth.hatch), { pixelRatio: 2 });

    const before = firstLabelLayerId();
    const ch = C.choropleth;
    const src = { source: ch.source, 'source-layer': C.sources[ch.source].layer };
    map.addLayer(Object.assign({
      id: 'towns-fill', type: 'fill',
      paint: { 'fill-color': ch.noneColor, 'fill-opacity': ch.fillOpacity },
    }, src), before);
    map.addLayer(Object.assign({
      id: 'towns-hatch', type: 'fill',
      filter: ['==', ['get', 'unit_id'], ''],
      paint: { 'fill-pattern': 'hatch', 'fill-opacity': ch.fillOpacity },
    }, src), before);
    map.addLayer(Object.assign({
      id: 'towns-casing', type: 'line', layout: { 'line-join': 'round' },
      paint: { 'line-color': ch.outline.casing.color, 'line-width': ch.outline.casing.width, 'line-opacity': ch.outline.casing.opacity },
    }, src), before);
    map.addLayer(Object.assign({
      id: 'towns-outline', type: 'line', layout: { 'line-join': 'round' },
      paint: { 'line-color': ch.outline.line.color, 'line-width': ch.outline.line.width, 'line-opacity': ch.outline.line.opacity },
    }, src), before);

    C.overlays.filter((o) => !o.aboveSelected).forEach((o) => addOverlay(o, before));
    // The area-of-interest outline: above the towns and the flood zones, below the labels
    const aoi = C.aoiOutline;
    map.addLayer({
      id: 'aoi-outline', type: 'line', source: aoi.source, 'source-layer': C.sources[aoi.source].layer,
      layout: { 'line-join': 'round' },
      paint: {
        'line-color': aoi.color,
        'line-opacity': aoi.opacity,
        'line-width': ['interpolate', ['linear'], ['zoom']].concat(aoi.width.flat()),
      },
    }, before);
    map.addLayer(Object.assign({
      id: 'towns-selected', type: 'line',
      filter: ['==', ['get', 'unit_id'], ''],
      layout: { 'line-join': 'round' },
      paint: { 'line-color': P.selection.color, 'line-width': P.selection.width, 'line-opacity': P.selection.opacity },
    }, src), before);
    C.overlays.filter((o) => o.aboveSelected).forEach((o) => addOverlay(o, before));
  }

  // ---------------------------------------------------------------- controls
  // Click a feature of an overlay that has a popup: the text comes from the
  // builder named in config.js. Built with text nodes, never HTML strings.
  function addPopups() {
    // Topmost overlay first: the ones drawn above the selected-town outline, then the rest
    const ordered = C.overlays.filter((o) => o.popup)
      .sort((a, b) => Number(!!b.aboveSelected) - Number(!!a.aboveSelected));
    const clickable = (o) => o.layers
      .filter((l) => ['fill', 'circle', 'symbol'].includes(l.type)).map((l) => l.id);

    // A small box around the click, so a tap can hit a point
    const hit = (point, o) => {
      const big = o.layers.some((l) => l.type !== 'fill');
      const r = big ? 8 : 0;
      return map.queryRenderedFeatures(
        r ? [[point.x - r, point.y - r], [point.x + r, point.y + r]] : point,
        { layers: clickable(o).filter((id) => map.getLayer(id) && map.getLayoutProperty(id, 'visibility') !== 'none') });
    };

    map.on('mousemove', (e) => {
      const over = ordered.some((o) => hit(e.point, o).length) || map.queryRenderedFeatures(e.point, { layers: ['towns-fill'] }).length;
      map.getCanvas().style.cursor = over ? 'pointer' : '';
    });
    map.on('click', (e) => {
      for (const overlay of ordered) {
        const features = hit(e.point, overlay);
        if (!features.length) continue;
        const builder = C[overlay.popup];
        const { title, lines } = builder.rows(features[0].properties, FORMATS_FULL);
        const box = document.createElement('div');
        box.className = 'popup';
        const h = document.createElement('p');
        h.className = 'popup-title';
        h.textContent = title;
        box.appendChild(h);
        const dl = document.createElement('dl');
        for (const [label, value] of lines) {
          const row = document.createElement('div');
          if (label) {
            const dt = document.createElement('dt');
            dt.textContent = label;
            row.appendChild(dt);
          }
          const dd = document.createElement('dd');
          if (value && typeof value === 'object') {
            const a = document.createElement('a');
            a.href = value.href;
            a.textContent = value.text;
            a.target = '_blank';
            a.rel = 'noopener noreferrer';
            dd.appendChild(a);
          } else {
            dd.textContent = value;
            if (!label) dd.className = 'popup-lead';
          }
          row.appendChild(dd);
          dl.appendChild(row);
        }
        box.appendChild(dl);
        const where = features[0].geometry && features[0].geometry.type === 'Point'
          ? features[0].geometry.coordinates : e.lngLat;
        new maplibregl.Popup({ maxWidth: '300px' }).setLngLat(where).setDOMContent(box).addTo(map);
        return;   // the topmost overlay wins; the town panel stays as it is
      }
    });
  }

  // The Measure list, grouped. Built again once the dates have loaded, because
  // a label can carry the first year of the claims window.
  function renderMetricSelect() {
    const select = $('metric-select');
    select.replaceChildren();
    for (const key of Object.keys(C.groups)) {
      const group = document.createElement('optgroup');
      group.label = C.groups[key];
      for (const metric of C.metrics.filter((m) => m.group === key)) {
        const opt = document.createElement('option');
        opt.value = metric.id;
        opt.textContent = fill(metric.label);
        group.appendChild(opt);
      }
      select.appendChild(group);
    }
    select.value = state.metric;
  }

  function buildControls() {
    const bandBox = $('band-buttons');
    for (const band of C.bands) {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.textContent = band.label;
      btn.dataset.band = band.id;
      btn.addEventListener('click', () => { state.band = band.id; update(); });
      bandBox.appendChild(btn);
    }

    buildBasemapControl();

    renderMetricSelect();
    $('metric-select').addEventListener('change', () => { state.metric = $('metric-select').value; update(); });

    const toggles = $('layer-toggles');
    for (const overlay of C.overlays) {
      const label = document.createElement('label');
      label.className = 'toggle';
      const box = document.createElement('input');
      box.type = 'checkbox';
      box.checked = !!overlay.defaultOn;
      box.dataset.overlay = overlay.id;
      box.addEventListener('change', () => {
        for (const spec of overlay.layers) {
          map.setLayoutProperty(spec.id, 'visibility', box.checked ? 'visible' : 'none');
        }
        renderLegend();
      });
      const text = document.createElement('span');
      text.textContent = overlay.label;
      label.append(box, text);
      if (overlay.note) {
        const note = document.createElement('span');
        note.className = 'note';
        note.textContent = '(' + overlay.note + ')';
        label.appendChild(note);
      }
      toggles.appendChild(label);
    }

    buildAbout();
  }

  // ---------------------------------------------------------------- basemap
  const BM = C.basemaps;
  let lightIds = [], streetsIds = [];   // the merged style's two layer groups
  let basemapRanges = {};               // each basemap layer's own zoom range
  let noteEl = null;

  function storedBasemap() {
    let id = null;
    try { id = localStorage.getItem(BM.storageKey); } catch (e) { /* storage blocked: use the default */ }
    return BM.options.some((o) => o.id === id) ? id : BM.defaultId;
  }

  async function fetchJson(url) {
    const response = await fetch(url);
    if (!response.ok) throw new Error(url + ': HTTP ' + response.status);
    return response.json();
  }

  // One style from the two: same sources, sprite and fonts, layer ids prefixed
  // with light: and streets:. Order: each style's lower layers (fills, lines),
  // then each style's symbols (labels and icons) on top, so the data layers,
  // added before the first label, sit above every road and below every label.
  async function buildBasemapStyle() {
    const [light, streets] = await Promise.all([fetchJson(BM.styles.light), fetchJson(BM.styles.streets)]);
    for (const key of ['sprite', 'glyphs']) {
      if (light[key] !== streets[key]) throw new Error('The two basemap styles use different ' + key + '; they cannot be merged.');
    }
    for (const id of Object.keys(light.sources)) {
      if (id in streets.sources && JSON.stringify(light.sources[id]) !== JSON.stringify(streets.sources[id])) {
        throw new Error('The two basemap styles define the source ' + id + ' differently; they cannot be merged.');
      }
    }
    const tag = (layers, prefix) => layers.map((l) => Object.assign({}, l, { id: prefix + l.id }));
    const L = tag(light.layers, 'light:'), S = tag(streets.layers, 'streets:');
    const low = (layers) => layers.filter((l) => l.type !== 'symbol');
    const sym = (layers) => layers.filter((l) => l.type === 'symbol');
    lightIds = L.map((l) => l.id);
    streetsIds = S.map((l) => l.id);
    basemapRanges = {};
    for (const l of L.concat(S)) basemapRanges[l.id] = [l.minzoom === undefined ? 0 : l.minzoom, l.maxzoom === undefined ? 24 : l.maxzoom];
    return {
      version: 8,
      sprite: light.sprite,
      glyphs: light.glyphs,
      sources: Object.assign({}, light.sources, streets.sources),
      layers: low(L).concat(low(S), sym(L), sym(S)),
    };
  }

  function buildBasemapControl() {
    $('basemap-heading').textContent = BM.heading;
    $('basemap-hint').textContent = BM.hint.replace('{zoom}', BM.autoSwitchZoom);
    const box = $('basemap-options');
    for (const opt of BM.options) {
      const label = document.createElement('label');
      label.className = 'radio';
      const input = document.createElement('input');
      input.type = 'radio';
      input.name = 'basemap';
      input.value = opt.id;
      input.checked = opt.id === state.basemap;
      input.addEventListener('change', () => {
        if (!input.checked) return;
        state.basemap = opt.id;
        try { localStorage.setItem(BM.storageKey, opt.id); } catch (e) { /* not remembered */ }
        applyBasemap();
      });
      label.append(input, document.createTextNode(' ' + opt.label));
      box.appendChild(label);
    }
  }

  // The imagery layer sits above the Streets style's land and water fills and
  // below its roads and labels. It fades out between maxzoom and fadeToZoom; the
  // Streets style underneath shows through.
  function addImagery() {
    const im = BM.imagery;
    map.addSource('imagery', {
      type: 'raster', tiles: im.tiles, tileSize: im.tileSize, maxzoom: im.maxzoom, attribution: im.attribution,
    });
    const firstLine = map.getStyle().layers.find((l) => l.id.startsWith('streets:') && l.type === 'line');
    map.addLayer({
      id: 'imagery', type: 'raster', source: 'imagery',
      layout: { visibility: 'none' },
      paint: { 'raster-opacity': ['interpolate', ['linear'], ['zoom'], im.maxzoom, 1, im.fadeToZoom, 0] },
    }, firstLine ? firstLine.id : undefined);

    noteEl = document.createElement('div');
    noteEl.className = 'map-note';
    noteEl.hidden = true;
    noteEl.textContent = im.note.replace('{zoom}', im.maxzoom);
    map.getContainer().appendChild(noteEl);
  }

  // Basemap layers that are never shown (see hideLayers in config.js)
  function hiddenBasemapLayer(id) {
    return BM.hideLayers.includes(id.replace(/^(light|streets):/, ''));
  }

  // Show or hide a basemap layer, within an optional zoom window that is
  // intersected with the layer's own range
  function setBasemapLayer(id, visible, lo, hi) {
    const own = basemapRanges[id];
    if (hiddenBasemapLayer(id)) visible = false;
    const min = Math.max(own[0], lo === undefined ? 0 : lo);
    const max = Math.min(own[1], hi === undefined ? 24 : hi);
    if (!visible || min >= max) {
      map.setLayoutProperty(id, 'visibility', 'none');
      return;
    }
    map.setLayoutProperty(id, 'visibility', 'visible');
    map.setLayerZoomRange(id, min, max);
  }

  // Auto: Light below autoSwitchZoom, Streets from it, by layer zoom ranges (the
  // map evaluates them every frame, so the two sets of layers swap at exactly
  // that zoom from the same tiles). Light and Streets: one set at every zoom.
  // Imagery: the Streets set plus the imagery layer.
  function applyBasemap() {
    const mode = state.basemap;
    const T = BM.autoSwitchZoom;
    for (const id of lightIds) {
      if (mode === 'auto') setBasemapLayer(id, true, 0, T);
      else setBasemapLayer(id, mode === 'light');
    }
    for (const id of streetsIds) {
      if (mode === 'auto') setBasemapLayer(id, true, T, 24);
      else setBasemapLayer(id, mode === 'streets' || mode === 'imagery');
    }
    const imagery = mode === 'imagery';
    map.setLayoutProperty('imagery', 'visibility', imagery ? 'visible' : 'none');
    noteEl.hidden = !imagery;
    const f = C.choropleth.fade;
    const full = imagery ? BM.imagery.fillOpacity : C.choropleth.fillOpacity;
    for (const id of ['towns-fill', 'towns-hatch']) {
      map.setPaintProperty(id, 'fill-opacity',
        ['interpolate', ['linear'], ['zoom'], f.fullUntil, full, f.noneBy, 0]);
    }
  }

  // ------------------------------------------------------------------- about
  function el(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  }

  // The dialog body is built from config.js each time the dates arrive, so its
  // {ref_date} and the per-county lines are the data's, never typed
  function renderAbout() {
    const A = C.about;
    const body = $('about-body');
    body.replaceChildren();
    for (const s of A.sections) {
      body.appendChild(el('h3', null, s.heading));
      for (const text of s.paragraphs) body.appendChild(el('p', null, fill(text)));
      if (s.perCounty) {
        if (notAssigned && notAssigned.rows.length) {
          const ul = el('ul');
          for (const r of notAssigned.rows) {
            const line = fill(s.perCounty)
              .replace('{name}', r.unit_name)
              .replace('{claims_all}', FORMATS.int(r.claims_all))
              .replace('{paid_all}', FORMATS.usd(r.paid_all))
              .replace('{policies_first}', FORMATS.int(r.policies_first))
              .replace('{policies_ref}', FORMATS.int(r.policies_ref));
            ul.appendChild(el('li', null, line));
          }
          body.appendChild(ul);
        } else if (notAssignedFailed) {
          body.appendChild(el('p', null, C.ranking.notAssignedFailed));
        }
      }
      if (s.links) {
        const ul = document.createElement('ul');
        for (const link of s.links) {
          const li = document.createElement('li');
          const a = document.createElement('a');
          a.href = link.url;
          a.textContent = link.label;
          a.target = '_blank';
          a.rel = 'noopener noreferrer';
          li.appendChild(a);
          ul.appendChild(li);
        }
        body.appendChild(ul);
      }
    }
  }

  function buildAbout() {
    const A = C.about;
    const dialog = $('about');
    $('about-btn').textContent = A.button;
    $('about-title').textContent = A.title;
    $('about-close').textContent = A.closeText;
    $('about-close').setAttribute('aria-label', A.closeLabel);
    renderAbout();
    $('about-btn').addEventListener('click', () => dialog.showModal());
    $('about-close').addEventListener('click', () => dialog.close());
    // A click on the dimmed backdrop closes it too
    dialog.addEventListener('click', (e) => { if (e.target === dialog) dialog.close(); });
  }

  // ------------------------------------------------------------- town panel
  // Click a town: its name, facts, the table of the three bands, the selected
  // band as a share of the town, and the insurance and claims sections. All
  // text is in config.js (townPanel); DOM nodes are built with textContent,
  // never HTML strings.
  const P = C.townPanel;
  let selected = null;           // unit_id of the selected town
  const isPhone = () => window.matchMedia(P.phoneMedia).matches;

  function renderBandTable(props, band) {
    const T = P.bands;
    const table = $('town-bands');
    table.replaceChildren();
    table.appendChild(el('caption', 'sr-only', T.caption));
    const head = el('tr');
    head.appendChild(Object.assign(el('th', null, T.bandColumn), { scope: 'col' }));
    for (const col of T.columns) {
      head.appendChild(Object.assign(el('th', 'num', col.label), { scope: 'col' }));
    }
    table.appendChild(el('thead')).appendChild(head);
    const body = el('tbody');
    for (const b of C.bands) {
      const row = el('tr', b.id === band.id ? 'is-selected' : '');
      const th = Object.assign(el('th', null), { scope: 'row' });
      const pick = el('button', 'tp-band', b.shortLabel || b.label);
      pick.type = 'button';
      pick.dataset.band = b.id;
      pick.setAttribute('aria-pressed', String(b.id === band.id));
      pick.addEventListener('click', () => {
        state.band = b.id;
        update();
        document.querySelector('#town-bands button[data-band="' + b.id + '"]').focus();
      });
      th.appendChild(pick);
      if (b.id === band.id) row.setAttribute('aria-current', 'true');
      row.appendChild(th);
      for (const col of T.columns) {
        row.appendChild(el('td', 'num', FORMATS[col.format](valueOf(props, col.measure + '_' + b.suffix) || 0)));
      }
      body.appendChild(row);
    }
    table.appendChild(body);
    $('town-bands-hint').textContent = T.rowHint;
  }

  function renderShares(props, band) {
    const S = P.shares;
    $('town-shares-heading').textContent = S.heading.replace('{band}', band.label);
    const dl = $('town-shares');
    dl.replaceChildren();
    for (const r of S.rows) {
      const share = valueOf(props, r.measure + '_' + band.suffix + '_share');
      const total = valueOf(props, r.total);
      const text = share === null ? S.none : FORMATS.pct1(share) + (total === null ? '' : ' of ' + FORMATS[r.format](total));
      const row = el('div');
      row.append(el('dt', null, r.label), el('dd', null, text));
      dl.appendChild(row);
    }
    const o = S.over65;
    const old = valueOf(props, o.measure + '_' + band.suffix);
    const row = el('div');
    row.append(el('dt', null, o.label), el('dd', null, old === null ? S.none : FORMATS[o.format](old)));
    dl.appendChild(row);
    $('town-shares-note').textContent = S.note;
  }

  function renderSections(props) {
    const box = $('town-sections');
    box.replaceChildren();
    const t = tokens();
    const x = { refDate: t.ref_date, firstDate: t.first_date, sinceYear: t.since_year };
    for (const s of P.sections) {
      box.appendChild(el('h3', 'tp-h3', s.heading));
      const dl = el('dl', 'tp-facts');
      for (const [label, value] of s.rows(props, FORMATS, x)) {
        const row = el('div');
        row.append(el('dt', null, label), el('dd', null, value));
        dl.appendChild(row);
      }
      box.appendChild(dl);
      for (const note of s.notes) box.appendChild(el('p', 'tp-note', note));
    }
  }

  function renderTown() {
    markRanking();
    const section = $('town');
    const props = selected && towns.get(selected);
    $('town-empty').textContent = P.emptyHint;
    $('town-close').textContent = P.closeText;
    $('town-close').setAttribute('aria-label', P.closeLabel);
    if (!props) {
      section.dataset.state = 'empty';
      $('town-empty').hidden = false;
      $('town-detail').hidden = true;
      return;
    }
    const band = bandById(state.band);
    section.dataset.state = 'open';
    $('town-empty').hidden = true;
    $('town-detail').hidden = false;

    $('town-title').textContent = props.unit_name || props.unit_id;
    $('town-sub').textContent = P.kindNotes[props.unit_kind] || '';

    const facts = $('town-facts');
    facts.replaceChildren();
    for (const fact of P.facts) {
      if (props[fact.column] === undefined || props[fact.column] === null) continue;
      const row = el('div');
      row.append(el('dt', null, fact.label), el('dd', null, FORMATS[fact.format](props[fact.column])));
      facts.appendChild(row);
    }

    $('town-bands-heading').textContent = P.bands.heading;
    renderBandTable(props, band);
    renderShares(props, band);
    renderSections(props);
  }

  // fromList: chosen in the ranked list, so keep the keyboard focus there and
  // bring the whole town into view
  function selectTown(id, lngLat, fromList) {
    if (!towns.has(id)) return;
    selected = id;
    map.setFilter('towns-selected', ['==', ['get', 'unit_id'], id]);
    renderTown();
    if (!fromList) $('town-title').focus();
    // On a phone the sheet covers the lower part of the map: pad by the part that overlaps
    const overlap = isPhone()
      ? Math.max(0, $('map').getBoundingClientRect().bottom - $('town').getBoundingClientRect().top) : 0;
    const pad = { bottom: overlap };
    if (fromList) {
      const b = townBounds(id);
      if (b) map.fitBounds(b, { padding: { top: 40, left: 40, right: 40, bottom: 40 + overlap }, duration: 400, maxZoom: 12 });
    } else if (lngLat && isPhone()) {
      // On a phone the sheet covers the bottom of the map: keep the clicked spot in view
      map.easeTo({ center: lngLat, padding: pad, duration: 300 });
    }
  }

  // Bounds of a town from the tiles already loaded (zoom 7 covers the area)
  function townBounds(id) {
    const ch = C.choropleth;
    const feats = map.querySourceFeatures(ch.source, {
      sourceLayer: C.sources[ch.source].layer, filter: ['==', ['get', 'unit_id'], id] });
    let b = null;
    const walk = (c) => {
      if (typeof c[0] === 'number') {
        b = b || [c[0], c[1], c[0], c[1]];
        b = [Math.min(b[0], c[0]), Math.min(b[1], c[1]), Math.max(b[2], c[0]), Math.max(b[3], c[1])];
      } else c.forEach(walk);
    };
    feats.forEach((f) => walk(f.geometry.coordinates));
    return b && [[b[0], b[1]], [b[2], b[3]]];
  }

  // ------------------------------------------------------------ ranked list
  function renderRanking() {
    const R = C.ranking;
    const band = bandById(state.band);
    const metric = metricById(state.metric);
    const col = metricColumn(metric, band);
    const name = fill(metric.label);
    const bandText = metric.kind === 'band' ? ', ' + band.label : '';
    const text = (s) => s.replace('{metric}', name).replace('{band}', bandText);
    $('ranking-summary').textContent = R.heading;
    $('ranking-intro').textContent = text(R.intro) + (metric.rank === 'asc' ? ' ' + R.introAsc : '');

    const rows = Array.from(towns.values()).map((p) => ({ p, v: valueOf(p, col) }));
    const byName = (a, b) => String(a.p.unit_name).localeCompare(String(b.p.unit_name));
    const sign = metric.rank === 'asc' ? 1 : -1;
    const ranked = rows.filter((r) => r.v !== null && (!metric.zeroIsNone || r.v > 0))
      .sort((a, b) => sign * (a.v - b.v) || byName(a, b));
    const notShown = metric.missing ? rows.filter((r) => r.v === null).sort(byName) : [];
    $('ranking-count').textContent = !ranked.length ? R.empty
      : (metric.kind === 'band' ? R.count.replace('{n}', ranked.length)
        : R.countFixed.replace('{n}', ranked.length).replace('{total}', rows.length));

    const list = $('ranking-list');
    list.setAttribute('aria-label', text(R.listLabel));
    list.hidden = !(ranked.length || notShown.length);
    list.replaceChildren();
    const item = (r, rankText) => {
      const li = document.createElement('li');
      const btn = el('button', 'rk-item');
      btn.type = 'button';
      btn.dataset.unit = r.p.unit_id;
      btn.append(el('span', 'rk-rank', rankText), el('span', 'rk-name', r.p.unit_name || r.p.unit_id),
                 el('span', 'rk-value', r.v === null ? '\u2013' : FORMATS[metric.format](r.v)));
      btn.addEventListener('click', () => {
        selectTown(r.p.unit_id, null, true);
        $('ranking-announce').textContent = R.announce.replace('{name}', r.p.unit_name || r.p.unit_id);
      });
      li.appendChild(btn);
      return li;
    };
    ranked.forEach((r, i) => list.appendChild(item(r, String(i + 1) + '.')));
    if (notShown.length) {
      list.appendChild(el('li', 'rk-sub', R.notShown + ' (' + notShown.length + ')'));
      notShown.forEach((r) => list.appendChild(item(r, '')));
    }

    const note = $('ranking-note');
    if (notAssigned) {
      note.textContent = fill(R.notAssigned)
        .replace('{claims}', FORMATS.int(notAssigned.claims_all))
        .replace('{paid}', FORMATS.usd(notAssigned.paid_all))
        .replace('{policies_first}', FORMATS.int(notAssigned.policies_first))
        .replace('{policies_ref}', FORMATS.int(notAssigned.policies_ref));
    } else {
      note.textContent = notAssignedFailed ? R.notAssignedFailed : '';
    }
    markRanking();
  }

  function markRanking() {
    document.querySelectorAll('#ranking-list .rk-item').forEach((b) => {
      if (b.dataset.unit === selected) b.setAttribute('aria-current', 'true');
      else b.removeAttribute('aria-current');
    });
  }

  function clearTown() {
    if (!selected) return;
    selected = null;
    map.setFilter('towns-selected', ['==', ['get', 'unit_id'], '']);
    renderTown();
    map.easeTo({ padding: { bottom: 0 }, duration: 300 });
  }

  function addTownClick() {
    // A click on a feature of an overlay with a popup (a building) opens that
    // popup and leaves the panel alone
    const popupLayers = C.overlays.filter((o) => o.popup)
      .flatMap((o) => o.layers.filter((l) => ['fill', 'circle', 'symbol'].includes(l.type)).map((l) => l.id));
    map.on('click', 'towns-fill', (e) => {
      const box = [[e.point.x - 8, e.point.y - 8], [e.point.x + 8, e.point.y + 8]];
      const shown = popupLayers.filter((id) => map.getLayoutProperty(id, 'visibility') !== 'none');
      if (shown.length && map.queryRenderedFeatures(box, { layers: shown }).length) return;
      if (!e.features || !e.features.length) return;
      selectTown(e.features[0].properties.unit_id, e.lngLat);
    });
    $('town-close').addEventListener('click', clearTown);
    document.addEventListener('keydown', (e) => {
      if (e.key === 'Escape' && !$('about').open) clearTown();
    });
  }

  // ------------------------------------------------------------------ legend
  function legendRow(kind, color, text) {
    const row = document.createElement('div');
    row.className = 'legend-row';
    const sym = document.createElement('span');
    sym.className = 'sym ' + (kind === 'swatch' ? '' : kind);
    if (kind === 'line') sym.style.borderTopColor = color;
    else sym.style.background = color;
    const label = document.createElement('span');
    label.textContent = text;
    row.append(sym, label);
    return row;
  }

  function legendBlock(title) {
    const block = document.createElement('div');
    block.className = 'legend-block';
    const h = document.createElement('p');
    h.className = 'legend-title';
    h.textContent = title;
    block.appendChild(h);
    return block;
  }

  function legendNote(text) {
    const p = document.createElement('p');
    p.className = 'legend-note';
    p.textContent = text;
    return p;
  }

  function renderLegend() {
    const box = $('legend');
    box.replaceChildren();
    if (!current) return;
    const { band, metric, cls, nMissing } = current;
    const ch = C.choropleth;
    const fmt = FORMATS[metric.format];

    const choro = legendBlock(fill(metric.label) + (metric.kind === 'band' ? ': ' + band.label : ''));
    if (metric.zeroIsNone) choro.appendChild(legendRow('swatch', ch.noneColor, ch.noneLabel));
    cls.colors.forEach((color, i) => {
      let text;
      if (cls.labels) text = cls.labels[i];
      else if (!cls.breaks.length) text = 'Any amount';
      else if (i === 0) text = 'Under ' + fmt(cls.breaks[0]);
      else if (i === cls.colors.length - 1) text = fmt(cls.breaks[i - 1]) + ' or more';
      else text = fmt(cls.breaks[i - 1]) + ' to ' + fmt(cls.breaks[i]);
      choro.appendChild(legendRow('swatch', color, text));
    });
    if (metric.missing && nMissing > 0) {
      choro.appendChild(legendRow('hatch', ch.noValueColor, metric.missing.replace('{n}', nMissing)));
    }
    if (metric.kind === 'band') choro.appendChild(legendNote(ch.scaleNote));
    if (metric.note) choro.appendChild(legendNote(fill(metric.note)));
    box.appendChild(choro);

    const aoiBlock = document.createElement('div');
    aoiBlock.className = 'legend-block';
    aoiBlock.appendChild(legendRow('line', C.aoiOutline.color, C.aoiOutline.legend));
    box.appendChild(aoiBlock);

    for (const overlay of C.overlays) {
      const on = document.querySelector('input[data-overlay="' + overlay.id + '"]').checked;
      if (!on) continue;
      const block = legendBlock(overlay.label);
      for (const row of overlay.legend) block.appendChild(legendRow(row.kind, row.color, row.label));
      box.appendChild(block);
    }
  }

  // ------------------------------------------------------------------ update
  function update() {
    const band = bandById(state.band);
    const metric = metricById(state.metric);
    const col = metricColumn(metric, band);
    const cls = classesFor(metric);

    map.setPaintProperty('towns-fill', 'fill-color', colorExpression(metric, col, cls));
    map.setFilter('towns-hatch', hatchFilter(metric, col));
    const nMissing = metric.missing
      ? Array.from(towns.values()).filter((p) => valueOf(p, col) === null).length : 0;

    current = { band, metric, cls, nMissing };

    document.querySelectorAll('#band-buttons button').forEach((btn) => {
      btn.setAttribute('aria-pressed', String(btn.dataset.band === state.band));
      btn.disabled = metric.kind !== 'band';
    });
    $('band-hint').textContent = metric.kind === 'band' ? C.bandHint : C.bandHintFixed;
    $('metric-select').value = state.metric;
    renderLegend();
    renderRanking();
    renderTown();
  }

  // ------------------------------------------------------------------- start
  async function start() {
    document.title = C.page.title;
    document.querySelector('.app-header h1').textContent = C.page.heading;
    document.querySelector('.subtitle').textContent = C.page.subtitle;
    $('map').setAttribute('aria-label', C.page.mapLabel);

    state.basemap = storedBasemap();
    buildControls();

    const protocol = new pmtiles.Protocol();
    maplibregl.addProtocol('pmtiles', protocol.tile);
    const urls = {}, files = {};
    for (const [id, src] of Object.entries(C.sources)) {
      urls[id] = new URL(src.url, location.href).href;
      files[id] = new pmtiles.PMTiles(urls[id]);
      protocol.add(files[id]);
    }

    // First view: the extent of one source (a hash in the URL overrides it)
    const header = await files[C.map.fitToSource].getHeader();
    const bounds = [[header.minLon, header.minLat], [header.maxLon, header.maxLat]];

    const basemapStyle = await buildBasemapStyle();

    map = new maplibregl.Map({
      container: 'map',
      style: basemapStyle,
      bounds,
      fitBoundsOptions: { padding: C.map.fitPadding },
      minZoom: C.map.minZoom,
      maxZoom: C.map.maxZoom,
      hash: true,
      attributionControl: false,
    });
    map.addControl(new maplibregl.AttributionControl({ compact: true, customAttribution: C.attribution }));
    map.addControl(new maplibregl.NavigationControl({ showCompass: false }), 'top-right');
    map.addControl(new maplibregl.ScaleControl({ unit: 'imperial' }), 'bottom-left');

    // The panel can change the map's size (phone layout, collapsing the panel)
    new ResizeObserver(() => map.resize()).observe($('map'));

    map.on('error', (e) => showError('Map error: ' + ((e.error && e.error.message) || 'unknown'), e.error));

    // The records not placed in a town: a failure is shown, and the map goes on.
    // The dates in the file label the policy and claims text, so the texts that
    // carry them are drawn again once it has loaded.
    const redraw = () => {
      renderAbout();
      renderMetricSelect();
      if (current) { renderLegend(); renderRanking(); renderTown(); }
    };
    loadNotAssigned().then(redraw).catch((err) => {
      notAssignedFailed = true;
      showError('The records not placed in a town did not load: ' + err.message, err);
      redraw();
    });

    const townsReady = loadTowns(files[C.choropleth.source], C.sources[C.choropleth.source].layer);
    await new Promise((resolve) => map.on('load', resolve));
    towns = await townsReady;

    addImagery();
    addMapLayers(urls);
    applyBasemap();
    addPopups();
    addTownClick();
    if (isPhone() && !C.ranking.openOnPhone) $('ranking').open = false;
    update();

    // Handles for testing
    window.floodMap = {
      map, state,
      setBand: (id) => { state.band = id; update(); },
      setMetric: (id) => { state.metric = id; update(); },
      selectTown: (id) => selectTown(id),
      clearTown,
      selected: () => selected,
      current: () => current,
      townCount: () => towns.size,
    };
    document.body.dataset.ready = 'true';
  }

  start().catch((err) => showError('The map could not start: ' + err.message, err));
})();
