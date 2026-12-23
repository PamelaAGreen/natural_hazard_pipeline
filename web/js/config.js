/* Everything the map shows, in one place. app.js reads this and has no layer,
   metric, band, color or label of its own: to add a metric, a band or an
   overlay layer, add an entry here.

   Column names come from configs/_web.yaml (the exported columns). */

// Colors. Okabe-Ito hues for the flood zones, the gauge-gap outline and the
// gauges (safe for the common kinds of color blindness); ColorBrewer Purples,
// 5 of 6 classes, for the sequential choropleth (light to dark, so it also
// reads in grayscale). Structures are warm (dark red, orange, grey) so they
// stand out from the blue flood zones; dark red and orange also differ in
// lightness, not only in hue.
const COLORS = {
  sfha: '#0072B2',        // flood zone: 100-year (SFHA)
  pct02: '#56B4E9',       // flood zone: additional risk in a 500-year flood
  structSfha: '#a50f15',  // structure in the 100-year (SFHA): dark red
  structPct02: '#f28e1c', // structure with additional risk in a 500-year flood: orange
  structOutside: '#8c8c8c', // structure outside both: grey
  // Building outlines use the same red and orange as the NSI points, so one
  // color means one flood band on both layers.
  buildingOutside: '#e6d6ad',   // matched building outside both: light tan
  buildingUnmatched: '#a3a3a3', // building with no NSI record: grey, whatever its band
  gap: '#D55E00',         // gauge-gap outline
  gaugeStream: '#222222',
  gaugeCoastal: '#009E73',
};

const CONFIG = {
  // Basemap. The two OpenFreeMap styles are merged into ONE map style at start
  // (they share one vector tile source, sprite and fonts), so switching between
  // them never reloads the map: the data layers, the selected subbasin and the
  // view stay as they are. Each style's layers are shown or hidden by mode and,
  // in Auto, by zoom.
  //   styles           the two style URLs
  //   autoSwitchZoom   Auto shows Light below this zoom and Streets from it
  //   options          the radio buttons; the first is the default (defaultId)
  //   hint             text under the radio buttons; {zoom} is autoSwitchZoom
  //   hideLayers       basemap layers (by their name in the styles) that are hidden
  //                    in every mode. The styles draw OpenStreetMap's buildings,
  //                    which are patchy (mapped in some areas, missing in others),
  //                    so with the Building outlines overlay off they would look like
  //                    our data. Buildings come only from the overlay.
  //   storageKey       where the choice is remembered (localStorage)
  //   imagery          USGS Imagery Only (The National Map), raster tiles drawn above
  //                    the Streets style's land and water fills and below its roads
  //                    and labels. maxzoom: the service stops at zoom 16 (scale
  //                    1:9,028; zoom 17 and up return 404) and its zoom 16 tiles
  //                    are the sharpest it has. The imagery is fully opaque up to
  //                    maxzoom, fades out by fadeToZoom, and the Streets style
  //                    underneath shows beyond. note: the small label on the map
  //                    while Imagery is chosen ({zoom} is maxzoom).
  //                    subbasinFillOpacity: the choropleth opacity while imagery
  //                    is shown, lower than choropleth.fillOpacity.
  basemaps: {
    heading: 'Basemap',
    storageKey: 'floodmap.basemap',
    defaultId: 'auto',
    styles: {
      light:   'https://tiles.openfreemap.org/styles/positron',
      streets: 'https://tiles.openfreemap.org/styles/liberty',
    },
    autoSwitchZoom: 13,
    hideLayers: ['building', 'building-3d'],
    options: [
      { id: 'auto',    label: 'Auto' },
      { id: 'light',   label: 'Light' },
      { id: 'streets', label: 'Streets' },
      { id: 'imagery', label: 'Imagery' },
    ],
    hint: 'Auto shows the Light map zoomed out and Streets from zoom {zoom}, where buildings appear.',
    imagery: {
      tiles: ['https://basemap.nationalmap.gov/arcgis/rest/services/USGSImageryOnly/MapServer/tile/{z}/{y}/{x}'],
      tileSize: 256,
      maxzoom: 16,
      fadeToZoom: 17,
      attribution: 'Imagery: <a href="https://www.usgs.gov/core-science-systems/national-geospatial-program/national-map" target="_blank" rel="noopener noreferrer">USGS The National Map</a> (USDA, USGS orthoimagery)',
      note: 'Imagery shown up to zoom {zoom}; street map beyond',
      subbasinFillOpacity: 0.5,
    },
  },

  // Shown in the map's attribution control, next to the basemap's own credit.
  attribution: 'Data: FEMA NFHL, USACE NSI, USGS; USA Structures (FEMA/ORNL)',

  map: {
    minZoom: 7,                 // the subbasin tiles start at zoom 7
    maxZoom: 18,
    fitToSource: 'structures',  // first view: this source's extent (from its PMTiles header)
    fitPadding: 24,
  },

  // PMTiles files under web/data/ and the layer name inside each.
  // Paths are relative to index.html.
  sources: {
    huc12:       { url: 'data/huc12.pmtiles',       layer: 'huc12' },
    flood_zones: { url: 'data/flood_zones.pmtiles', layer: 'flood_zones' },
    gauges:      { url: 'data/gauges.pmtiles',      layer: 'gauges' },
    structures:  { url: 'data/structures.pmtiles',  layer: 'structures' },
    buildings:   { url: 'data/buildings.pmtiles',   layer: 'buildings' },
    aoi_outline: { url: 'data/aoi_outline.pmtiles', layer: 'aoi_outline' },
  },

  // Flood bands. A subbasin value is the sum of the column "<part>_<metric suffix>"
  // over the band's parts: huc12 columns sfha_*, pct02_*, out_*.
  // scale: which color scale the band uses (see scales below).
  // shortLabel: the name used in the subbasin panel, where space is tight.
  bands: [
    { id: 'sfha',   label: '100-year (SFHA)',                    shortLabel: '100-year',        parts: ['sfha'],          scale: 'flood' },
    { id: 'pct02',  label: 'Additional risk in a 500-year flood', shortLabel: 'Additional risk', parts: ['pct02'],         scale: 'flood' },
    { id: 'ext500', label: '500-year',                            shortLabel: '500-year',        parts: ['sfha', 'pct02'], scale: 'flood' },
    { id: 'out',    label: 'Outside both',                        shortLabel: 'Outside both',    parts: ['out'],           scale: 'outside' },
  ],
  defaultBand: 'sfha',
  bandHint: '100-year and 500-year include all structures within each flood zone. ' +
    'Additional risk: structures outside the 100-year flood zone that would flood in a 500-year flood. ' +
    'Many municipalities now plan for the 500-year flood as storms grow larger and more frequent.',

  // Color scales. The breaks of a scale are computed from the values of its
  // "basis" band for the chosen metric, so every band on the scale shares the
  // same colors and breaks: the same color means the same amount.
  scales: [
    { id: 'flood',   basis: 'ext500',
      legend: 'Shared color scale for the 100-year, additional risk and 500-year views; breaks from the 500-year values.' },
    { id: 'outside', basis: 'out',
      legend: 'Separate color scale for Outside both; breaks from its own values. Colors are not comparable with the flood views.' },
  ],

  // Metrics. suffix: the column suffix in huc12.pmtiles. format: usd | int.
  metrics: [
    { id: 'value', label: 'Structure value',  suffix: 'val_struct', format: 'usd',
      note: 'USACE modeled estimate of structure value, not assessed or market value.' },
    { id: 'count', label: 'Structures',       suffix: 'n_struct',   format: 'int' },
    { id: 'night', label: 'Night population', suffix: 'pop_night',  format: 'int',
      note: 'NSI estimate of people in the structures at 2 AM.' },
    { id: 'day',   label: 'Day population',   suffix: 'pop_day',    format: 'int',
      note: 'NSI estimate of people in the structures at 2 PM.' },
  ],
  defaultMetric: 'value',

  choropleth: {
    source: 'huc12',
    classes: 5,
    method: 'quantile',         // breaks from the data: quantiles of the non-zero values
    palette: ['#dadaeb', '#bcbddc', '#9e9ac8', '#756bb1', '#54278f'],
    noneColor: '#eceff1',       // subbasins with nothing in the band
    noneLabel: 'None in this band',
    fillOpacity: 0.8,
    // The fill fades out as you zoom in, in every basemap (the outlines stay): full
    // opacity up to zoom fullUntil, none from zoom noneBy.
    fade: { fullUntil: 12, noneBy: 14 },
    // Subbasin outlines: a white casing under a thin dark grey line, so they
    // show on light and on dark fills (widths in px)
    outline: {
      casing: { color: '#ffffff', width: 2,   opacity: 0.9 },
      line:   { color: '#4a4f57', width: 0.7, opacity: 1 },
    },
    statsZoom: 7,               // tiles read once at this zoom to get every subbasin's values
  },

  // Outline of the area of interest: a dark line above the subbasins and the
  // flood zones, below the basemap labels. Always on. width: [zoom, px] stops.
  aoiOutline: {
    source: 'aoi_outline',
    color: '#111111',
    width: [[6, 2.5], [14, 3.5]],
    opacity: 1,
    legend: 'Area of interest (Rhode Island)',
  },

  // Bold dashed outline: structures in the chosen band and no stream gauge.
  gaugeGap: {
    countColumn: 'n_struct',            // structures in the band (summed over its parts)
    gaugeColumn: 'n_gauges_stream',     // stream gauges in the subbasin
    color: COLORS.gap,
    width: 3.2,
    dash: [2, 1.4],
    label: 'No stream gauge',
    description: 'Structures in this band, but no stream gauge in the subbasin',
  },

  // Subbasin panel: click a subbasin to open it. It sits at the top of the
  // controls column on a wide screen and is a bottom sheet on a phone
  // (phoneMedia is the same width as the @media rule in css/style.css).
  // Numbers come from the subbasin's own tile attributes (huc12.pmtiles) and,
  // for the occupancy table, from the JSON file below. {band} in a text is
  // replaced by the label of the band chosen on the map.
  subbasinPanel: {
    phoneMedia: '(max-width: 720px)',
    emptyHint: 'Click a subbasin on the map to see its flood exposure.',
    closeText: '×',
    closeLabel: 'Close subbasin details',
    codeLabel: 'HUC12',
    selection: { color: '#1d2733', width: 3.2, opacity: 0.95 },   // outline of the selected subbasin

    // Facts, in order. units: the value times factor, then the suffix; the
    // first unit is shown first, the others in brackets.
    facts: [
      { label: 'Area', column: 'areasqkm', digits: 1,
        units: [{ factor: 0.386102, suffix: 'sq mi' }, { factor: 1, suffix: 'sq km' }] },
      { label: 'Stream gauges', column: 'n_gauges_stream' },
      { label: 'Coastal gauges', column: 'n_gauges_coastal' },
    ],

    // Shown when the chosen band has structures in the subbasin and the subbasin
    // has no stream gauge (the same test as the dashed outline on the map)
    gapMark: 'No stream gauge: this subbasin has structures in the selected band ({band}), but no stream gauge.',

    // Table of the four bands. Each column is a metric from the list above.
    bands: {
      heading: 'Flood bands',
      caption: 'Structures, structure value and population in each flood band',
      bandColumn: 'Band',
      selectedLabel: 'selected band',
      rowHint: 'Select a band to show it on the map and in the occupancy table below.',
      columns: [
        { metric: 'count', label: 'Structures' },
        { metric: 'value', label: 'Value' },
        { metric: 'night', label: 'Night pop.' },
        { metric: 'day',   label: 'Day pop.' },
      ],
    },

    // Vulnerable occupancies in the chosen band, from huc12_occupancy.json.
    // bandValues: band part (see bands above) -> flood_band value in that file.
    // fields: the columns of that file. A row that is not in the file means none.
    occupancy: {
      url: 'data/huc12_occupancy.json',
      heading: 'Vulnerable occupancies: {band}',
      caption: 'Vulnerable occupancies in the selected flood band',
      loading: 'Loading occupancy data…',
      loadError: 'The occupancy data did not load.',
      noneText: 'No vulnerable occupancies in this band.',
      noneCell: '–',
      typeColumn: 'Type',
      structuresColumn: 'Structures',
      nightColumn: 'Night (2\u00a0AM)',
      dayColumn: 'Day (2\u00a0PM)',
      ageKey: 'People are shown as under 65 / aged 65 and over (NSI estimate).',
      bandValues: { sfha: 'SFHA', pct02: '0.2 PCT', out: 'OUTSIDE' },
      fields: {
        huc12: 'huc12', band: 'flood_band', group: 'occ_group', structures: 'n_struct',
        nightUnder: 'pop2amu65', nightOver: 'pop2amo65', dayUnder: 'pop2pmu65', dayOver: 'pop2pmo65',
      },
      groups: [
        { id: 'EDU1', label: 'Schools and libraries' },
        { id: 'RES6', label: 'Nursing homes' },
        { id: 'COM6', label: 'Hospitals' },
        { id: 'RES5', label: 'Dormitories and prisons' },
        { id: 'RES2', label: 'Manufactured homes' },
        { id: 'GOV2', label: 'Emergency response' },
      ],
    },
  },

  // Gauge icons, drawn in the browser (shape: circle | diamond).
  icons: [
    { name: 'gauge-stream',  shape: 'circle',  color: COLORS.gaugeStream },
    { name: 'gauge-coastal', shape: 'diamond', color: COLORS.gaugeCoastal },
  ],

  // Building popup text. The tiles leave out empty values, so every field is
  // read as "maybe missing" and a missing one is simply not shown.
  //   bands        flood_band value -> label, as the legend and toggles say it
  //   nsiBands     the same bands as a short phrase, for the "NSI point method" line
  //   rows(p, f)   the lines of the popup for the feature properties p; f has the
  //                formatters int and usd. Returns { title, lines: [[label, value]] }.
  buildingPopup: {
    bands: { 'SFHA': '100-year (SFHA)', '0.2 PCT': 'Additional risk in a 500-year flood', 'OUTSIDE': 'Outside both' },
    nsiBands: { 'SFHA': '100-year (SFHA)', '0.2 PCT': 'additional risk in a 500-year flood', 'OUTSIDE': 'outside' },
    rows(p, f) {
      const has = (v) => v !== undefined && v !== null && v !== '';
      const band = (v) => (has(v) ? (this.bands[v] || v) : null);
      const lines = [];
      const pair = (label, under, over) => {
        if (!has(under) && !has(over)) return;
        const part = (v, text) => (has(v) ? f.int(v) + ' ' + text : 'unknown ' + text);
        lines.push([label, part(under, 'under 65') + ', ' + part(over, 'aged 65 and over')]);
      };
      if (!(p.matched === true || p.matched === 'true')) {
        lines.push(['', 'No NSI record']);
        if (has(p.occ_cls)) lines.push(['Occupancy class (USA Structures)', p.occ_cls]);
        if (has(p.flood_band)) lines.push(['Flood band', band(p.flood_band)]);
        return { title: 'Building (USA Structures outline)', lines };
      }
      if (has(p.flood_band)) lines.push(['Flood band', band(p.flood_band)]);
      if (has(p.flood_band_nsi) && p.flood_band_nsi !== p.flood_band) {
        lines.push(['NSI point method', this.nsiBands[p.flood_band_nsi] || p.flood_band_nsi]);
      }
      if (has(p.use_type)) lines.push(['Use type', p.use_type]);
      if (has(p.occ_codes)) lines.push(['Occupancy codes', p.occ_codes]);
      if (has(p.n_nsi)) lines.push(['NSI structures', f.int(p.n_nsi)]);
      if (has(p.val_struct)) lines.push(['Structure value', f.usd(p.val_struct) + ' (USACE modeled estimate)']);
      pair('Night population (2 AM)', p.pop2amu65, p.pop2amo65);
      pair('Day population (2 PM)', p.pop2pmu65, p.pop2pmo65);
      return { title: 'Building (USA Structures outline)', lines };
    },
  },

  // Gauge popup. Same shape as buildingPopup, but a value may be { text, href }
  // for a link. drainage_area is shown in square miles: the USGS field description
  // gives no unit, square miles is USGS's convention (contributing_drainage_area
  // says so).
  gaugePopup: {
    pageUrl: 'https://waterdata.usgs.gov/monitoring-location/',
    linkText: 'Open the USGS monitoring-location page',
    types: { 'ST': 'Stream gauge', 'ST-TS': 'Stream gauge (tidal)', 'OC-CO': 'Coastal gauge' },
    rows(p, f) {
      const has = (v) => v !== undefined && v !== null && v !== '';
      const lines = [];
      let link = null;
      if (has(p.site_type_code)) lines.push(['Type', this.types[p.site_type_code] || p.site_type_code]);
      if (has(p.id)) {
        const site = String(p.id).replace(/^USGS-/, '');
        lines.push(['USGS site', site]);
        link = { text: this.linkText, href: this.pageUrl + encodeURIComponent(site) };
      }
      if (has(p.drainage_area) && !isNaN(Number(p.drainage_area))) {
        lines.push(['Drainage area', Number(p.drainage_area).toLocaleString('en-US') + ' sq mi']);
      }
      if (link) lines.push(['', link]);
      return { title: has(p.monitoring_location_name) ? p.monitoring_location_name : 'Gauge', lines };
    },
  },

  // NSI structure popup (a point). ctx.subbasinName(huc12) gives the subbasin name.
  structurePopup: {
    rows(p, f, ctx) {
      const has = (v) => v !== undefined && v !== null && v !== '';
      const bands = CONFIG.buildingPopup.bands;
      const lines = [];
      const pair = (label, under, over) => {
        if (!has(under) && !has(over)) return;
        const part = (v, text) => (has(v) ? f.int(v) + ' ' + text : 'unknown ' + text);
        lines.push([label, part(under, 'under 65') + ', ' + part(over, 'aged 65 and over')]);
      };
      if (has(p.occtype)) lines.push(['Occupancy type', p.occtype]);
      if (has(p.flood_band)) lines.push(['Flood band', bands[p.flood_band] || p.flood_band]);
      if (has(p.fema_zone)) lines.push(['FEMA flood zone', p.fema_zone]);
      if (has(p.huc12)) {
        const name = ctx && ctx.subbasinName ? ctx.subbasinName(p.huc12) : null;
        lines.push(['Subbasin', name ? name + ' (' + p.huc12 + ')' : p.huc12]);
      }
      if (has(p.val_struct)) lines.push(['Structure value', f.usd(p.val_struct) + ' (USACE modeled estimate)']);
      pair('Night population (2 AM)', p.pop2amu65, p.pop2amo65);
      pair('Day population (2 PM)', p.pop2pmu65, p.pop2pmo65);
      return { title: 'NSI structure (point)', lines };
    },
  },

  // Ranked list of subbasins, under the subbasin panel. It ranks by the metric
  // and band chosen on the map and is a second way to pick a subbasin: each
  // entry is a button. {metric}, {band}, {n}, {name} are replaced.
  ranking: {
    heading: 'Rank subbasins',
    intro: 'Ranked by {metric}, {band}. Choose a subbasin to open its details.',
    count: '{n} subbasins have any in this band.',
    listLabel: 'Subbasins ranked by {metric}, {band}',
    empty: 'No subbasin has any in this band.',
    gapTag: 'no stream gauge',
    announce: 'Selected {name}.',
    openOnPhone: false,
  },

  // About dialog. Each section has a heading, paragraphs (strings) and
  // optionally links: [{ label, url }] shown as a list under the paragraphs.
  about: {
    button: 'About',
    title: 'About this map',
    closeText: '×',
    closeLabel: 'Close the About panel',
    sections: [
      { heading: 'What it shows', paragraphs: [
        'How many structures, how much structure value and how many people are in each flood band, subbasin by subbasin (HUC12 watersheds). Click a subbasin, or pick one from the ranked list, to see its numbers.',
        'The code behind it works for any area of interest: the area is set in one configuration file, and Rhode Island is the worked example shown here.',
      ] },
      { heading: 'How to read the map', paragraphs: [
        'The four bands. 100-year is the FEMA special flood hazard area (a 1 percent chance of flooding in any year). Additional risk is the area outside it that would flood in a 500-year flood (the 0.2 percent annual chance zone, including areas protected by levees). 500-year is the two together. Outside both is everything else.',
        'Colors. The subbasin colors fade out as you zoom in and are gone by zoom 14, leaving the outlines so the buildings and imagery show; zoom out to see them. The 100-year, additional risk and 500-year views share one color scale, with breaks taken from the 500-year values, so the same color means the same amount in all three. Outside both has its own scale, so its colors cannot be compared with the flood views. Changing the metric recomputes the breaks.',
        'The dashed orange outline marks a subbasin that has structures in the chosen band and no USGS stream gauge. It says nothing about monitoring by others.',
        'Buildings and NSI points. Building outlines (zoom 13 and closer) are colored by the flood band of the outline, using FEMA’s rule: a building is in a flood zone if any part of it touches the zone, however small the overlap. NSI points (zoom 11 and closer, off by default) mark one spot for each structure, usually inside its building, so a building that only touches a zone at a corner is outside by its point. The subbasin totals, the panel tables and the ranked list count NSI points, so they differ from what the outlines show. Grey outlines have no NSI point.',
      ] },
      { heading: 'Data and vintages', paragraphs: [
        'Structures, value and population: USACE National Structure Inventory (NSI), 2026 release. Value is a modeled depreciated replacement cost without land, not an assessed or market value. Population is a modeled estimate for 2 AM (night) and 2 PM (day), split into under 65 and aged 65 and over.',
        'Building outlines: USA Structures (FEMA and Oak Ridge National Laboratory). About 79 percent are mapped from 2025 imagery, and the rest from older imagery, mostly 2011 and 2019, so newer buildings may be missing. Outlines are approximate and can be offset by a few metres from the imagery. Each NSI point is linked to the outline that contains it or, failing that, the nearest one within 20 metres.',
        'Flood zones: FEMA National Flood Hazard Layer, as published when the data was last pulled.',
        'Gauges: USGS monitoring locations (stream and coastal). Subbasins: USGS Watershed Boundary Dataset, HUC12. Both as served by USGS when last pulled.',
        'Imagery (under Basemap): USGS Imagery Only from The National Map, built from USDA and USGS orthoimagery. Image dates and detail vary by place. It is shown up to zoom 16, the most detail the service has; beyond that it fades out and the street map shows instead.',
        'Basemap: OpenFreeMap, OpenMapTiles and OpenStreetMap. Auto (the default) shows the Light map zoomed out and the Streets map from zoom 13, where buildings appear; Light, Streets and Imagery fix the choice at every zoom. Some sources refresh nightly and others by hand (NSI, USA Structures, WBD), and these web layers are exported by hand, so they can be older than the sources.',
      ] },
      { heading: 'Limits', paragraphs: [
        'These are screening-level estimates, not a vetted risk assessment. The NSI is meant for screening and regional analysis, so read the HUC12 totals rather than single structures. Values are not market values and tend to run low, population is modeled from census blocks and leaves out visitors and people outdoors, and mobile homes may be undercounted. Flood zones are regulatory maps, not a forecast of any one storm, and a structure outside both bands can still flood.',
      ], links: [
        { label: 'Limits of the data, in full (08_spatial_joins/README.md on GitHub)',
          url: 'https://github.com/PamelaAGreen/natural_hazard_pipeline/blob/main/08_spatial_joins/README.md#limits-of-the-data' },
      ] },
      { heading: 'Credits', paragraphs: [
        'By Pamela Green.',
        'Pipeline techniques learned while working through the exercises in Matt Forrest’s SpatialLab (Modern GIS) course; skills taken from it are credited in the repo.',
        'Built by Pamela Green with Claude Code (Anthropic) as an AI coding assistant.',
      ], links: [
        { label: 'Matt Forrest’s SpatialLab', url: 'https://forrest.nyc/go/spatial-lab/' },
        { label: 'Source code on GitHub', url: 'https://github.com/PamelaAGreen/natural_hazard_pipeline' },
      ] },
    ],
  },

  // Overlay layers, in drawing order. Each entry is a toggle in the panel.
  //   layers      MapLibre layer specs (the source is added for you)
  //   belowLabels draw under the basemap's place names
  //   aboveGap    draw above the gauge-gap outline
  //   legend      rows shown while the overlay is on (kind: swatch|circle|diamond)
  //   popup       optional: the name of a popup builder in this file (clicking a
  //               feature of the overlay's layers opens it)
  overlays: [
    {
      id: 'flood_zones',
      label: 'Flood zones',
      source: 'flood_zones',
      defaultOn: false,
      belowLabels: true,
      aboveGap: false,
      layers: [{
        id: 'flood-zones-fill',
        type: 'fill',
        'source-layer': 'flood_zones',
        paint: {
          'fill-color': ['case', ['==', ['get', 'SFHA_TF'], 'T'], COLORS.sfha, COLORS.pct02],
          'fill-opacity': 0.55,
        },
      }],
      legend: [
        { kind: 'swatch', color: COLORS.sfha,  label: '100-year (SFHA)' },
        { kind: 'swatch', color: COLORS.pct02, label: 'Additional risk in a 500-year flood' },
      ],
    },
    {
      id: 'buildings',
      label: 'Buildings (USA Structures outlines)',
      note: 'zoom 13 and closer',
      source: 'buildings',
      defaultOn: true,
      belowLabels: true,
      aboveGap: false,
      popup: 'buildingPopup',
      layers: [
        {
          id: 'buildings-fill',
          type: 'fill',
          'source-layer': 'buildings',
          minzoom: 13,
          paint: {
            // not matched (or no matched value) is grey whatever the band
            'fill-color': ['case',
              ['!=', ['get', 'matched'], true], COLORS.buildingUnmatched,
              ['match', ['get', 'flood_band'],
                'SFHA', COLORS.structSfha,
                '0.2 PCT', COLORS.structPct02,
                COLORS.buildingOutside]],
            'fill-opacity': 0.9,
          },
        },
        {
          id: 'buildings-outline',
          type: 'line',
          'source-layer': 'buildings',
          minzoom: 14,
          paint: {
            'line-color': '#000000',
            'line-opacity': 0.3,
            'line-width': ['interpolate', ['linear'], ['zoom'], 14, 0.3, 17, 0.8],
          },
        },
      ],
      legend: [
        { kind: 'swatch', color: COLORS.structSfha,       label: '100-year (SFHA)' },
        { kind: 'swatch', color: COLORS.structPct02,      label: 'Additional risk in a 500-year flood' },
        { kind: 'swatch', color: COLORS.buildingOutside,  label: 'Outside both' },
        { kind: 'swatch', color: COLORS.buildingUnmatched, label: 'No NSI record (any flood band)' },
      ],
    },
    {
      id: 'structures',
      label: 'NSI structures (points)',   // used by the toggle, the legend, and any popup text
      note: 'zoom 11 and closer',
      source: 'structures',
      defaultOn: false,
      belowLabels: false,
      aboveGap: true,
      layers: [{
        id: 'structures-circle',
        type: 'circle',
        'source-layer': 'structures',
        minzoom: 11,
        paint: {
          'circle-radius': ['interpolate', ['linear'], ['zoom'], 11, 1.6, 14, 3, 17, 6],
          'circle-color': ['match', ['get', 'flood_band'],
            'SFHA', COLORS.structSfha,
            '0.2 PCT', COLORS.structPct02,
            COLORS.structOutside],
          'circle-stroke-color': '#ffffff',
          'circle-stroke-width': ['interpolate', ['linear'], ['zoom'], 11, 0, 14, 0.6],
          'circle-opacity': 0.9,
        },
      }],
      popup: 'structurePopup',
      legend: [
        { kind: 'circle', color: COLORS.structSfha,    label: '100-year (SFHA)' },
        { kind: 'circle', color: COLORS.structPct02,   label: 'Additional risk in a 500-year flood' },
        { kind: 'circle', color: COLORS.structOutside, label: 'Outside both' },
      ],
    },
    {
      id: 'gauges',
      label: 'Gauges',
      source: 'gauges',
      defaultOn: true,
      belowLabels: true,       // under the basemap's place names, so town names stay readable
      aboveGap: true,
      layers: [{
        id: 'gauges-symbol',
        type: 'symbol',
        'source-layer': 'gauges',
        layout: {
          // site_type_code: ST and ST-TS are stream gauges, OC-CO is coastal
          'icon-image': ['match', ['get', 'site_type_code'], 'OC-CO', 'gauge-coastal', 'gauge-stream'],
          // Radius grows with zoom: about 3 px at zoom 8 up to 7 px at zoom 13 (the
          // icon's circle is 8 px in radius at icon-size 1)
          'icon-size': ['interpolate', ['linear'], ['zoom'], 8, 0.375, 13, 0.875],
          'icon-allow-overlap': true,
          'icon-ignore-placement': true,
        },
      }],
      popup: 'gaugePopup',
      legend: [
        { kind: 'circle',  color: COLORS.gaugeStream,  label: 'Stream gauge' },
        { kind: 'diamond', color: COLORS.gaugeCoastal, label: 'Coastal gauge' },
      ],
    },
  ],
};
