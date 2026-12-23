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
      id: 'huc12-casing', type: 'line', source: ch.source, 'source-layer': C.sources[ch.source].layer,
      layout: { 'line-join': 'round' },
      paint: { 'line-color': ch.outline.casing.color, 'line-width': ch.outline.casing.width, 'line-opacity': ch.outline.casing.opacity },
    }, before);
    map.addLayer({
      id: 'huc12-outline', type: 'line', source: ch.source, 'source-layer': C.sources[ch.source].layer,
      layout: { 'line-join': 'round' },
      paint: { 'line-color': ch.outline.line.color, 'line-width': ch.outline.line.width, 'line-opacity': ch.outline.line.opacity },
    }, before);

    C.overlays.filter((o) => !o.aboveGap).forEach((o) => addOverlay(o, before));
    // The area-of-interest outline: above the subbasins and the flood zones, below the labels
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
    map.addLayer({
      id: 'huc12-gap', type: 'line', source: ch.source, 'source-layer': C.sources[ch.source].layer,
      filter: gapFilter(bandById(state.band)),
      layout: { 'line-join': 'round' },
      paint: { 'line-color': C.gaugeGap.color, 'line-width': C.gaugeGap.width, 'line-dasharray': C.gaugeGap.dash },
    }, before);
    map.addLayer({
      id: 'huc12-selected', type: 'line', source: ch.source, 'source-layer': C.sources[ch.source].layer,
      filter: ['==', ['get', 'huc12'], ''],
      layout: { 'line-join': 'round' },
      paint: { 'line-color': P.selection.color, 'line-width': P.selection.width, 'line-opacity': P.selection.opacity },
    }, before);
    C.overlays.filter((o) => o.aboveGap).forEach((o) => addOverlay(o, before));
  }

  // ---------------------------------------------------------------- controls
  // Click a feature of an overlay that has a popup: the text comes from the
  // builder named in config.js. Built with text nodes, never HTML strings.
  function addPopups() {
    // Topmost overlay first: the ones drawn above the gap outline, then the rest
    const ordered = C.overlays.filter((o) => o.popup)
      .sort((a, b) => Number(!!b.aboveGap) - Number(!!a.aboveGap));
    const clickable = (o) => o.layers
      .filter((l) => ['fill', 'circle', 'symbol'].includes(l.type)).map((l) => l.id);
    const ctx = { subbasinName: (code) => (subbasins.get(code) || {}).name };

    // A small box around the click, so a tap can hit a gauge icon or a point
    const hit = (point, o) => {
      const big = o.layers.some((l) => l.type !== 'fill');
      const r = big ? 8 : 0;
      return map.queryRenderedFeatures(
        r ? [[point.x - r, point.y - r], [point.x + r, point.y + r]] : point,
        { layers: clickable(o).filter((id) => map.getLayer(id) && map.getLayoutProperty(id, 'visibility') !== 'none') });
    };

    map.on('mousemove', (e) => {
      const over = ordered.some((o) => hit(e.point, o).length) || map.queryRenderedFeatures(e.point, { layers: ['huc12-fill'] }).length;
      map.getCanvas().style.cursor = over ? 'pointer' : '';
    });
    map.on('click', (e) => {
      for (const overlay of ordered) {
        const features = hit(e.point, overlay);
        if (!features.length) continue;
        const builder = C[overlay.popup];
        const { title, lines } = builder.rows(features[0].properties, FORMATS_FULL, ctx);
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
        return;   // the topmost overlay wins; the subbasin panel stays as it is
      }
    });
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

    buildBasemapControl();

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
    const full = imagery ? BM.imagery.subbasinFillOpacity : C.choropleth.fillOpacity;
    map.setPaintProperty('huc12-fill', 'fill-opacity',
      ['interpolate', ['linear'], ['zoom'], f.fullUntil, full, f.noneBy, 0]);
  }

  // ------------------------------------------------------------------- about
  function buildAbout() {
    const A = C.about;
    const dialog = $('about');
    $('about-btn').textContent = A.button;
    $('about-title').textContent = A.title;
    $('about-close').textContent = A.closeText;
    $('about-close').setAttribute('aria-label', A.closeLabel);
    const body = $('about-body');
    for (const s of A.sections) {
      const h = document.createElement('h3');
      h.textContent = s.heading;
      body.appendChild(h);
      for (const text of s.paragraphs) {
        const p = document.createElement('p');
        p.textContent = text;
        body.appendChild(p);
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
    $('about-btn').addEventListener('click', () => dialog.showModal());
    $('about-close').addEventListener('click', () => dialog.close());
    // A click on the dimmed backdrop closes it too
    dialog.addEventListener('click', (e) => { if (e.target === dialog) dialog.close(); });
  }

  // ---------------------------------------------------------- subbasin panel
  // Click a subbasin: its name, facts, the table of the four bands and the
  // vulnerable occupancies in the chosen band. All text is in config.js
  // (subbasinPanel); DOM nodes are built with textContent, never HTML strings.
  const P = C.subbasinPanel;
  let selected = null;           // huc12 code of the selected subbasin
  let occupancy = null;          // Map: huc12 code -> rows of huc12_occupancy.json (null until loaded)
  let occupancyFailed = false;
  const isPhone = () => window.matchMedia(P.phoneMedia).matches;

  function el(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  }

  function factValue(fact, raw) {
    const n = Number(raw) || 0;
    if (!fact.units) return FORMATS.int(n);
    const digits = fact.digits === undefined ? 0 : fact.digits;
    const parts = fact.units.map((u) => (n * u.factor).toLocaleString('en-US',
      { minimumFractionDigits: digits, maximumFractionDigits: digits }) + ' ' + u.suffix);
    return parts[0] + (parts.length > 1 ? ' (' + parts.slice(1).join(', ') + ')' : '');
  }

  function renderBandTable(props, band) {
    const T = P.bands;
    const table = $('subbasin-bands');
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
      const pick = el('button', 'sb-band', b.shortLabel || b.label);
      pick.type = 'button';
      pick.dataset.band = b.id;
      pick.setAttribute('aria-pressed', String(b.id === band.id));
      pick.addEventListener('click', () => {
        state.band = b.id;
        update();
        document.querySelector('#subbasin-bands button[data-band="' + b.id + '"]').focus();
      });
      th.appendChild(pick);
      if (b.id === band.id) row.setAttribute('aria-current', 'true');
      row.appendChild(th);
      for (const col of T.columns) {
        const metric = metricById(col.metric);
        row.appendChild(el('td', 'num', FORMATS[metric.format](bandValue(props, b, metric.suffix))));
      }
      body.appendChild(row);
    }
    table.appendChild(body);
    $('subbasin-bands-hint').textContent = T.rowHint;
  }

  // Totals per occupancy group for one subbasin and the parts of one band
  function occupancyTotals(code, band) {
    const O = P.occupancy, F = O.fields;
    const wanted = band.parts.map((part) => O.bandValues[part]);
    const rows = (occupancy.get(code) || []).filter((r) => wanted.includes(r[F.band]));
    return O.groups.map((g) => {
      const mine = rows.filter((r) => r[F.group] === g.id);
      const sum = (key) => mine.reduce((s, r) => s + (Number(r[F[key]]) || 0), 0);
      return { label: g.label, structures: sum('structures'),
        nightUnder: sum('nightUnder'), nightOver: sum('nightOver'),
        dayUnder: sum('dayUnder'), dayOver: sum('dayOver') };
    });
  }

  function renderOccupancy(code, band) {
    const O = P.occupancy;
    const box = $('subbasin-occ');
    box.replaceChildren();
    $('subbasin-occ-heading').textContent = O.heading.replace('{band}', band.shortLabel || band.label);
    if (occupancyFailed) { box.appendChild(el('p', 'sb-note', O.loadError)); return; }
    if (!occupancy) { box.appendChild(el('p', 'sb-note', O.loading)); return; }
    const totals = occupancyTotals(code, band);
    if (!totals.some((t) => t.structures > 0)) { box.appendChild(el('p', 'sb-note', O.noneText)); return; }

    const table = el('table', 'sb-table');
    table.appendChild(el('caption', 'sr-only', O.caption));
    const head = el('tr');
    for (const [text, cls] of [[O.typeColumn, null], [O.structuresColumn, 'num'], [O.nightColumn, 'num'], [O.dayColumn, 'num']]) {
      head.appendChild(Object.assign(el('th', cls, text), { scope: 'col' }));
    }
    table.appendChild(el('thead')).appendChild(head);
    const body = el('tbody');
    const pair = (a, b, has) => (has ? FORMATS.int(a) + ' / ' + FORMATS.int(b) : O.noneCell);
    for (const t of totals) {
      const has = t.structures > 0;
      const row = el('tr');
      row.appendChild(Object.assign(el('th', null, t.label), { scope: 'row' }));
      row.appendChild(el('td', 'num', FORMATS.int(t.structures)));
      row.appendChild(el('td', 'num', pair(t.nightUnder, t.nightOver, has)));
      row.appendChild(el('td', 'num', pair(t.dayUnder, t.dayOver, has)));
      body.appendChild(row);
    }
    table.appendChild(body);
    const scroll = el('div', 'sb-scroll');
    scroll.appendChild(table);
    box.append(scroll, el('p', 'sb-note', O.ageKey));
  }

  function renderSubbasin() {
    markRanking();
    const section = $('subbasin');
    const props = selected && subbasins.get(selected);
    $('subbasin-empty').textContent = P.emptyHint;
    $('subbasin-close').textContent = P.closeText;
    $('subbasin-close').setAttribute('aria-label', P.closeLabel);
    if (!props) {
      section.dataset.state = 'empty';
      $('subbasin-empty').hidden = false;
      $('subbasin-detail').hidden = true;
      return;
    }
    const band = bandById(state.band);
    section.dataset.state = 'open';
    $('subbasin-empty').hidden = true;
    $('subbasin-detail').hidden = false;

    $('subbasin-title').textContent = props.name || props.huc12;
    $('subbasin-code').textContent = P.codeLabel + ' ' + props.huc12;

    const facts = $('subbasin-facts');
    facts.replaceChildren();
    for (const fact of P.facts) {
      if (props[fact.column] === undefined || props[fact.column] === null) continue;
      const row = el('div');
      row.append(el('dt', null, fact.label), el('dd', null, factValue(fact, props[fact.column])));
      facts.appendChild(row);
    }

    const g = C.gaugeGap;
    const gap = $('subbasin-gap');
    const hasGap = bandValue(props, band, g.countColumn) > 0 && (Number(props[g.gaugeColumn]) || 0) === 0;
    gap.hidden = !hasGap;
    gap.textContent = hasGap ? P.gapMark.replace('{band}', band.shortLabel || band.label) : '';
    gap.style.setProperty('--gap-color', g.color);

    $('subbasin-bands-heading').textContent = P.bands.heading;
    renderBandTable(props, band);
    renderOccupancy(props.huc12, band);
  }

  // fromList: chosen in the ranked list, so keep the keyboard focus there and
  // bring the whole subbasin into view
  function selectSubbasin(code, lngLat, fromList) {
    if (!subbasins.has(code)) return;
    selected = code;
    map.setFilter('huc12-selected', ['==', ['get', 'huc12'], code]);
    renderSubbasin();
    if (!fromList) $('subbasin-title').focus();
    // On a phone the sheet covers the lower part of the map: pad by the part that overlaps
    const overlap = isPhone()
      ? Math.max(0, $('map').getBoundingClientRect().bottom - $('subbasin').getBoundingClientRect().top) : 0;
    const pad = { bottom: overlap };
    if (fromList) {
      const b = subbasinBounds(code);
      if (b) map.fitBounds(b, { padding: { top: 40, left: 40, right: 40, bottom: 40 + overlap }, duration: 400, maxZoom: 11 });
    } else if (lngLat && isPhone()) {
      // On a phone the sheet covers the bottom of the map: keep the clicked spot in view
      map.easeTo({ center: lngLat, padding: pad, duration: 300 });
    }
  }

  // Bounds of a subbasin from the huc12 tiles already loaded (zoom 7 covers the area)
  function subbasinBounds(code) {
    const ch = C.choropleth;
    const feats = map.querySourceFeatures(ch.source, {
      sourceLayer: C.sources[ch.source].layer, filter: ['==', ['get', 'huc12'], code] });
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
    const fill = (s) => s.replace('{metric}', metric.label.toLowerCase()).replace('{band}', band.shortLabel || band.label);
    $('ranking-summary').textContent = R.heading;
    $('ranking-intro').textContent = fill(R.intro);

    const g = C.gaugeGap;
    const rows = Array.from(subbasins.values())
      .map((p) => ({ p, v: bandValue(p, band, metric.suffix) }))
      .filter((r) => r.v > 0)
      .sort((a, b) => b.v - a.v || String(a.p.name).localeCompare(String(b.p.name)));
    $('ranking-count').textContent = rows.length ? R.count.replace('{n}', rows.length) : R.empty;

    const list = $('ranking-list');
    list.setAttribute('aria-label', fill(R.listLabel));
    list.hidden = !rows.length;
    list.replaceChildren();
    rows.forEach((r, i) => {
      const li = document.createElement('li');
      const btn = el('button', 'rk-item');
      btn.type = 'button';
      btn.dataset.huc12 = r.p.huc12;
      btn.append(el('span', 'rk-rank', String(i + 1) + '.'), el('span', 'rk-name', r.p.name || r.p.huc12),
                 el('span', 'rk-value', FORMATS[metric.format](r.v)));
      const gap = bandValue(r.p, band, g.countColumn) > 0 && (Number(r.p[g.gaugeColumn]) || 0) === 0;
      if (gap) btn.appendChild(el('span', 'rk-tag', R.gapTag));
      btn.addEventListener('click', () => {
        selectSubbasin(r.p.huc12, null, true);
        $('ranking-announce').textContent = R.announce.replace('{name}', r.p.name || r.p.huc12);
      });
      li.appendChild(btn);
      list.appendChild(li);
    });
    markRanking();
  }

  function markRanking() {
    document.querySelectorAll('#ranking-list .rk-item').forEach((b) => {
      if (b.dataset.huc12 === selected) b.setAttribute('aria-current', 'true');
      else b.removeAttribute('aria-current');
    });
  }

  function clearSubbasin() {
    if (!selected) return;
    selected = null;
    map.setFilter('huc12-selected', ['==', ['get', 'huc12'], '']);
    renderSubbasin();
    map.easeTo({ padding: { bottom: 0 }, duration: 300 });
  }

  async function loadOccupancy() {
    const O = P.occupancy;
    const response = await fetch(O.url);
    if (!response.ok) throw new Error(O.url + ': HTTP ' + response.status);
    const byHuc = new Map();
    for (const row of await response.json()) {
      const key = row[O.fields.huc12];
      if (!byHuc.has(key)) byHuc.set(key, []);
      byHuc.get(key).push(row);
    }
    occupancy = byHuc;
  }

  function addSubbasinClick() {
    // A click on a feature of an overlay with a popup (a building) opens that
    // popup and leaves the panel alone
    const popupLayers = C.overlays.filter((o) => o.popup)
      .flatMap((o) => o.layers.filter((l) => ['fill', 'circle', 'symbol'].includes(l.type)).map((l) => l.id));
    map.on('click', 'huc12-fill', (e) => {
      const box = [[e.point.x - 8, e.point.y - 8], [e.point.x + 8, e.point.y + 8]];
      const shown = popupLayers.filter((id) => map.getLayoutProperty(id, 'visibility') !== 'none');
      if (shown.length && map.queryRenderedFeatures(box, { layers: shown }).length) return;
      if (!e.features || !e.features.length) return;
      selectSubbasin(e.features[0].properties.huc12, e.lngLat);
    });
    $('subbasin-close').addEventListener('click', clearSubbasin);
    document.addEventListener('keydown', (e) => {
      if (e.key === 'Escape' && !$('about').open) clearSubbasin();
    });
  }

  // ------------------------------------------------------------------ legend
  function legendRow(kind, color, text) {
    const row = document.createElement('div');
    row.className = 'legend-row';
    const sym = document.createElement('span');
    sym.className = 'sym ' + (kind === 'swatch' ? '' : kind);
    if (kind === 'dash' || kind === 'line') sym.style.borderTopColor = color;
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

    const aoiBlock = document.createElement('div');
    aoiBlock.className = 'legend-block';
    aoiBlock.appendChild(legendRow('line', C.aoiOutline.color, C.aoiOutline.legend));
    box.appendChild(aoiBlock);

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
    renderRanking();
    renderSubbasin();
  }

  // ------------------------------------------------------------------- start
  async function start() {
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

    // The occupancy table of the subbasin panel; a failure is shown, and the map goes on
    loadOccupancy().then(renderSubbasin).catch((err) => {
      occupancyFailed = true;
      showError(P.occupancy.loadError + ' ' + err.message, err);
      renderSubbasin();
    });

    const subbasinsReady = loadSubbasins(files[C.choropleth.source], C.sources[C.choropleth.source].layer);
    await new Promise((resolve) => map.on('load', resolve));
    subbasins = await subbasinsReady;

    addImagery();
    addMapLayers(urls);
    applyBasemap();
    addPopups();
    addSubbasinClick();
    if (isPhone() && !C.ranking.openOnPhone) $('ranking').open = false;
    update();

    // Handles for testing
    window.floodMap = {
      map, state,
      setBand: (id) => { state.band = id; update(); },
      setMetric: (id) => { state.metric = id; update(); },
      selectSubbasin: (code) => selectSubbasin(code),
      clearSubbasin,
      selected: () => selected,
      current: () => current,
      subbasinCount: () => subbasins.size,
    };
    document.body.dataset.ready = 'true';
  }

  start().catch((err) => showError('The map could not start: ' + err.message, err));
})();
