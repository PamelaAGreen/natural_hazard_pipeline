/* Map logic. Layers, metrics, bands, colors and labels come from config.js;
   nothing about the data is hard-coded here. */
(function () {
  'use strict';

  const C = CONFIG;
  const $ = (id) => document.getElementById(id);

  const state = { band: C.defaultBand, metric: C.defaultMetric };
  let map = null;
  let subbasins = null;        // Map: huc12 code -> attributes, read once from the zoom-7 tiles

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
    int: (v) => Math.round(v).toLocaleString('en-US'),
    usd: (v) => {
      const a = Math.abs(v);
      if (a >= 1e9) return '$' + sig3(v / 1e9) + 'B';
      if (a >= 1e6) return '$' + sig3(v / 1e6) + 'M';
      if (a >= 1e3) return '$' + sig3(v / 1e3) + 'K';
      return '$' + Math.round(v);
    },
  };

  // Whole numbers and whole dollars, for popups (the legend uses the short forms above)
  const FORMATS_FULL = {
    int: (v) => Math.round(Number(v)).toLocaleString('en-US'),
    usd: (v) => '$' + Math.round(Number(v)).toLocaleString('en-US'),
  };

  const bandById = (id) => C.bands.find((b) => b.id === id);
  const metricById = (id) => C.metrics.find((m) => m.id === id);
  const scaleById = (id) => C.scales.find((s) => s.id === id);

  // -------------------------------------------- tile attributes (no geometry)
  // The class breaks must come from every subbasin, not only the ones on screen,
  // so the huc12 tiles at the lowest zoom are read once and their attributes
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

  async function loadSubbasins(pm, layerName) {
    const header = await pm.getHeader();
    const z = Math.max(header.minZoom, C.choropleth.statsZoom);
    const range = tileRange(header, z);
    const jobs = [];
    for (let x = range.x0; x <= range.x1; x++) {
      for (let y = range.y0; y <= range.y1; y++) {
        jobs.push(pm.getZxy(z, x, y).then((tile) => (tile ? decodeTileAttributes(tile.data, layerName) : [])));
      }
    }
    const bySubbasin = new Map();
    for (const props of (await Promise.all(jobs)).flat()) {
      if (!bySubbasin.has(props.huc12)) bySubbasin.set(props.huc12, props);
    }
    if (!bySubbasin.size) throw new Error('No subbasin attributes found in ' + C.sources.huc12.url);
    return bySubbasin;
  }

  // ------------------------------------------------------ values and classes
  const column = (part, suffix) => part + '_' + suffix;
  const bandValue = (props, band, suffix) =>
    band.parts.reduce((sum, part) => sum + (Number(props[column(part, suffix)]) || 0), 0);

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

  // ------------------------------------------------------------ expressions
  const sumExpression = (columns) => {
    const terms = columns.map((c) => ['to-number', ['get', c], 0]);
    return terms.length === 1 ? terms[0] : ['+'].concat(terms);
  };

  function fillColorExpression(valueExpr, breaks, colors) {
    const classed = breaks.length
      ? ['step', valueExpr, colors[0]].concat(breaks.flatMap((b, i) => [b, colors[i + 1]]))
      : colors[0];
    return ['case', ['<=', valueExpr, 0], C.choropleth.noneColor, classed];
  }

  function gapFilter(band) {
    const g = C.gaugeGap;
    return ['all',
      ['>', sumExpression(band.parts.map((p) => column(p, g.countColumn))), 0],
      ['==', ['to-number', ['get', g.gaugeColumn], 0], 0]];
  }

  // ------------------------------------------------------------------ icons
  function drawIcon(shape, color) {
    const size = 48, c = size / 2;
    const canvas = document.createElement('canvas');
    canvas.width = canvas.height = size;
    const ctx = canvas.getContext('2d');
    ctx.fillStyle = color;
    ctx.strokeStyle = '#ffffff';
    ctx.lineWidth = 4;
    ctx.beginPath();
    if (shape === 'diamond') {
      const r = 19;
      ctx.moveTo(c, c - r); ctx.lineTo(c + r, c); ctx.lineTo(c, c + r); ctx.lineTo(c - r, c); ctx.closePath();
    } else {
      ctx.arc(c, c, 16, 0, Math.PI * 2);
    }
    ctx.fill();
    ctx.stroke();
    return ctx.getImageData(0, 0, size, size);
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
    for (const icon of C.icons) map.addImage(icon.name, drawIcon(icon.shape, icon.color), { pixelRatio: 2 });

    const before = firstLabelLayerId();
    const ch = C.choropleth;
    map.addLayer({
      id: 'huc12-fill', type: 'fill', source: ch.source, 'source-layer': C.sources[ch.source].layer,
      paint: { 'fill-color': ch.noneColor, 'fill-opacity': ch.fillOpacity },
    }, before);
    map.addLayer({
      id: 'huc12-outline', type: 'line', source: ch.source, 'source-layer': C.sources[ch.source].layer,
      paint: { 'line-color': ch.outline.color, 'line-width': ch.outline.width, 'line-opacity': ch.outline.opacity },
    }, before);

    C.overlays.filter((o) => !o.aboveGap).forEach((o) => addOverlay(o, before));
    map.addLayer({
      id: 'huc12-gap', type: 'line', source: ch.source, 'source-layer': C.sources[ch.source].layer,
      filter: gapFilter(bandById(state.band)),
      layout: { 'line-join': 'round' },
      paint: { 'line-color': C.gaugeGap.color, 'line-width': C.gaugeGap.width, 'line-dasharray': C.gaugeGap.dash },
    }, before);
    C.overlays.filter((o) => o.aboveGap).forEach((o) => addOverlay(o, before));
  }

  // ---------------------------------------------------------------- controls
  // Click a feature of an overlay that has a popup: the text comes from the
  // builder named in config.js. Built with text nodes, never HTML strings.
  function addPopups() {
    for (const overlay of C.overlays) {
      if (!overlay.popup) continue;
      const builder = C[overlay.popup];
      const clickable = overlay.layers.filter((l) => l.type === 'fill' || l.type === 'circle').map((l) => l.id);
      for (const id of clickable) {
        map.on('mouseenter', id, () => { map.getCanvas().style.cursor = 'pointer'; });
        map.on('mouseleave', id, () => { map.getCanvas().style.cursor = ''; });
        map.on('click', id, (e) => {
          if (!e.features || !e.features.length) return;
          const { title, lines } = builder.rows(e.features[0].properties, FORMATS_FULL);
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
            dd.textContent = value;
            if (!label) dd.className = 'popup-lead';
            row.appendChild(dd);
            dl.appendChild(row);
          }
          box.appendChild(dl);
          new maplibregl.Popup({ maxWidth: '300px' }).setLngLat(e.lngLat).setDOMContent(box).addTo(map);
        });
      }
    }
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
    $('band-hint').textContent = C.bandHint;

    const select = $('metric-select');
    for (const metric of C.metrics) {
      const opt = document.createElement('option');
      opt.value = metric.id;
      opt.textContent = metric.label;
      select.appendChild(opt);
    }
    select.addEventListener('change', () => { state.metric = select.value; update(); });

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

    $('about-btn').addEventListener('click', () => {
      document.dispatchEvent(new CustomEvent('about:open'));   // the panel itself comes in part 2
    });
  }

  // ------------------------------------------------------------------ legend
  function legendRow(kind, color, text) {
    const row = document.createElement('div');
    row.className = 'legend-row';
    const sym = document.createElement('span');
    sym.className = 'sym ' + (kind === 'swatch' ? '' : kind);
    if (kind === 'dash') sym.style.borderTopColor = color;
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

  let current = null;   // the last computed classes, used by renderLegend

  function renderLegend() {
    const box = $('legend');
    box.replaceChildren();
    if (!current) return;
    const { band, metric, scale, breaks, colors, nGap } = current;
    const fmt = FORMATS[metric.format];

    const choro = legendBlock(metric.label + ': ' + band.label);
    choro.appendChild(legendRow('swatch', C.choropleth.noneColor, C.choropleth.noneLabel));
    colors.forEach((color, i) => {
      let text;
      if (!breaks.length) text = 'Any amount';
      else if (i === 0) text = 'Under ' + fmt(breaks[0]);
      else if (i === colors.length - 1) text = fmt(breaks[i - 1]) + ' or more';
      else text = fmt(breaks[i - 1]) + ' to ' + fmt(breaks[i]);
      choro.appendChild(legendRow('swatch', color, text));
    });
    choro.appendChild(legendNote(scale.legend));
    if (metric.note) choro.appendChild(legendNote(metric.note));
    box.appendChild(choro);

    const gap = legendBlock(C.gaugeGap.label + (nGap === null ? '' : ' (' + nGap + ' subbasin' + (nGap === 1 ? '' : 's') + ')'));
    gap.appendChild(legendRow('dash', C.gaugeGap.color, C.gaugeGap.description));
    box.appendChild(gap);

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

    const rows = Array.from(subbasins.values());
    // Breaks come from the scale's basis band, so every band on the same scale
    // gets the same breaks and colors for a given metric
    const scale = scaleById(band.scale);
    const basis = bandById(scale.basis);
    const basisValues = rows.map((p) => bandValue(p, basis, metric.suffix));
    const breaks = computeBreaks(basisValues, C.choropleth.classes, metric.format);
    const colors = pickColors(C.choropleth.palette, breaks.length + 1);
    const valueExpr = sumExpression(band.parts.map((p) => column(p, metric.suffix)));

    map.setPaintProperty('huc12-fill', 'fill-color', fillColorExpression(valueExpr, breaks, colors));
    map.setFilter('huc12-gap', gapFilter(band));

    const g = C.gaugeGap;
    const nGap = rows.filter((p) =>
      bandValue(p, band, g.countColumn) > 0 && (Number(p[g.gaugeColumn]) || 0) === 0).length;

    current = { band, metric, scale, breaks, colors, nGap };

    document.querySelectorAll('#band-buttons button').forEach((btn) => {
      btn.setAttribute('aria-pressed', String(btn.dataset.band === state.band));
    });
    $('metric-select').value = state.metric;
    renderLegend();
  }

  // ------------------------------------------------------------------- start
  async function start() {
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

    map = new maplibregl.Map({
      container: 'map',
      style: C.basemapStyle,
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

    const subbasinsReady = loadSubbasins(files[C.choropleth.source], C.sources[C.choropleth.source].layer);
    await new Promise((resolve) => map.on('load', resolve));
    subbasins = await subbasinsReady;

    addMapLayers(urls);
    addPopups();
    update();

    // Handles for part 2 (the About panel) and for testing
    window.floodMap = {
      map, state,
      setBand: (id) => { state.band = id; update(); },
      setMetric: (id) => { state.metric = id; update(); },
      current: () => current,
      subbasinCount: () => subbasins.size,
    };
    document.body.dataset.ready = 'true';
  }

  start().catch((err) => showError('The map could not start: ' + err.message, err));
})();
