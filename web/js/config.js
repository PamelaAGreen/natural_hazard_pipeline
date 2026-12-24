/* Everything the map shows, in one place. app.js reads this and has no layer,
   metric, band, color or label of its own: to add a metric, a band or an
   overlay layer, add an entry here.

   Column names come from configs/_web.yaml (the exported columns). The shares,
   ratios and percentages are computed in transform/64_unit_flood_summary.sql;
   the map only colors and prints them. */

// Colors. Okabe-Ito hues for the flood zones (safe for the common kinds of
// color blindness); ColorBrewer Purples, 5 of 6 classes, for the sequential
// town fill (light to dark, so it also reads in grayscale) and PuOr for the
// diverging change in policies. Structures are warm (dark red, orange, grey)
// so they stand out from the blue flood zones; dark red and orange also differ
// in lightness, not only in hue.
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
  noValue: '#bdbdbd',     // a town with no value for the measure shown (hatched on top)
};

const CONFIG = {
  // The page's own text. The index.html text is the same, for a browser
  // that has not run the script. unit: what one reporting unit is called.
  page: {
    title: 'Flood exposure and flood insurance by town',
    heading: 'Flood exposure and flood insurance by town',
    subtitle: 'Worked example: Rhode Island',
    mapLabel: 'Map of flood exposure and flood insurance by town',
  },
  unit: { one: 'town', many: 'towns' },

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
  //                    fillOpacity: the town fill opacity while imagery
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
      fillOpacity: 0.5,
    },
  },

  // Shown in the map's attribution control, next to the basemap's own credit.
  attribution: 'Data: FEMA NFHL and OpenFEMA NFIP, USACE NSI, USA Structures (FEMA/ORNL), US Census Bureau',

  map: {
    minZoom: 7,                 // the town tiles start at zoom 7
    maxZoom: 18,
    fitToSource: 'towns',       // first view: this source's extent (from its PMTiles header)
    fitPadding: 24,
  },

  // PMTiles files under web/data/ and the layer name inside each.
  // Paths are relative to index.html.
  sources: {
    towns:       { url: 'data/towns.pmtiles',       layer: 'towns' },
    flood_zones: { url: 'data/flood_zones.pmtiles', layer: 'flood_zones' },
    structures:  { url: 'data/structures.pmtiles',  layer: 'structures' },
    buildings:   { url: 'data/buildings.pmtiles',   layer: 'buildings' },
    aoi_outline: { url: 'data/aoi_outline.pmtiles', layer: 'aoi_outline' },
  },

  // The claims and policies that could be placed in a county but not in a town
  // (no shape, so not in the tiles): one row per county, in a small JSON file.
  // The file also carries the dates that label the policy and claims windows.
  notAssigned: { url: 'data/unit_not_assigned.json' },

  // Flood bands. suffix: the part of a town column name that names the band,
  // as in buildings_<suffix>, buildings_<suffix>_share (configs/_web.yaml).
  bands: [
    { id: 'sfha',   label: '100-year (SFHA)',                    shortLabel: '100-year',        suffix: '100' },
    { id: 'pct02',  label: 'Additional risk in a 500-year flood', shortLabel: 'Additional risk', suffix: 'add500' },
    { id: 'ext500', label: '500-year',                            shortLabel: '500-year',        suffix: '500' },
  ],
  defaultBand: 'ext500',
  bandHint: '100-year and 500-year include all buildings within each flood zone. ' +
    'Additional risk: buildings outside the 100-year flood zone that would flood in a 500-year flood. ' +
    'Many municipalities now plan for the 500-year flood as storms grow larger and more frequent.',
  bandHintFixed: 'This measure does not depend on the flood band.',

  // What to color the towns by. Shown in the Measure list, in this order.
  //   group          'exposure' or 'insurance' (the headings of the list)
  //   kind           'band': the column follows the flood band buttons;
  //                  columnTemplate has {band}, replaced by the band's suffix.
  //                  'single': one column, whatever the band
  //   format         int | usd | pct1 | pct1s | ratio1 (see FORMATS in app.js)
  //   method         'quantile': breaks from the data (the non-zero values of
  //                  the basis band, so the three bands share colors), or
  //                  'fixed': breaks, labels and an optional palette set here
  //   zeroIsNone     a value of 0 is drawn as "None"
  //   missing        text for a town with no value (the column is absent in the
  //                  tile); those towns are grey and hatched. {n} is how many.
  //   rank           the order of the ranked list: 'desc' (largest first, the
  //                  default) or 'asc' (smallest, or steepest fall, first)
  //   {since} in a label is the first year of the claims window, from the data.
  metrics: [
    { id: 'bshare', group: 'exposure', kind: 'band',
      label: 'Buildings in the zone, share of the town’s buildings',
      columnTemplate: 'buildings_{band}_share', format: 'pct1', method: 'quantile', zeroIsNone: true,
      note: 'Buildings with any part inside the zone, as a share of all the buildings in the town.' },
    { id: 'pshare', group: 'exposure', kind: 'band',
      label: 'People at night in the zone, share of the town’s people',
      columnTemplate: 'people_{band}_share', format: 'pct1', method: 'quantile', zeroIsNone: true,
      note: 'NSI estimate of people in the structures at 2 AM, as a share of the town’s total.' },
    { id: 'bcount', group: 'exposure', kind: 'band',
      label: 'Buildings in the zone',
      columnTemplate: 'buildings_{band}', format: 'int', method: 'quantile', zeroIsNone: true,
      note: 'A count follows the size of the town: big towns look big.' },
    { id: 'pcount', group: 'exposure', kind: 'band',
      label: 'People at night in the zone',
      columnTemplate: 'people_{band}', format: 'int', method: 'quantile', zeroIsNone: true,
      note: 'NSI estimate of people in the structures at 2 AM. A count follows the size of the town.' },
    { id: 'ratio', group: 'insurance', kind: 'single',
      label: 'NFIP policies per 100 buildings in the 100-year zone',
      column: 'policies_per_100_buildings_100', format: 'ratio1', method: 'fixed',
      breaks: [25, 50, 75, 100],
      labels: ['Under 25', '25 to 50', '50 to 75', '75 to 100', '100 or more: many policies per building, not full coverage'],
      missing: 'Not shown: fewer than 50 buildings in the 100-year zone ({n} towns)',
      note: 'A policy is an insured unit, not a building, so a condominium building can have many. This is not the share of buildings insured.' },
    { id: 'change', group: 'insurance', kind: 'single',
      label: 'Change in policies in force, first date to reference date',
      column: 'policies_change_pct', format: 'pct1s', method: 'fixed', rank: 'asc',
      breaks: [-50, -10, 10, 30],
      labels: ['Fell by more than 50%', 'Fell by 10% to 50%', 'Within 10% either way', 'Rose by 10% to 30%', 'Rose by more than 30%'],
      palette: ['#e66101', '#fdb863', '#f7f7f7', '#b2abd2', '#5e3c99'],
      missing: 'Not shown: fewer than 50 policies at the start ({n} towns)',
      note: 'Policies in force on {ref_date} against {first_date}. Orange: fewer policies. Purple: more.' },
    { id: 'paid', group: 'insurance', kind: 'single',
      label: 'Paid on flood claims since {since}, per building',
      column: 'paid_since_per_building', format: 'usd', method: 'quantile', zeroIsNone: true,
      note: 'Dollars paid since {since} divided by all the buildings in the town. As paid, not adjusted for inflation. One storm can dominate a town.' },
  ],
  defaultMetric: 'bshare',
  groups: { exposure: 'Flood exposure (follows the flood band)', insurance: 'Flood insurance and claims' },

  choropleth: {
    source: 'towns',
    basisBand: 'ext500',        // the quantile breaks come from this band's values, for all bands
    classes: 5,
    palette: ['#dadaeb', '#bcbddc', '#9e9ac8', '#756bb1', '#54278f'],
    noneColor: '#eceff1',       // towns with nothing in the band
    noneLabel: 'None',
    noValueColor: COLORS.noValue,
    hatch: { color: '#4a4f57', size: 16, width: 2 },   // lines over a town with no value (px)
    fillOpacity: 0.8,
    scaleNote: 'The three flood bands share one color scale, with breaks taken from the 500-year values, so the same color means the same amount in all three.',
    // The fill fades out as you zoom in, in every basemap (the outlines stay): full
    // opacity up to zoom fullUntil, none from zoom noneBy.
    fade: { fullUntil: 12, noneBy: 14 },
    // Town outlines: a white casing under a thin dark grey line, so they
    // show on light and on dark fills (widths in px)
    outline: {
      casing: { color: '#ffffff', width: 2,   opacity: 0.9 },
      line:   { color: '#4a4f57', width: 0.7, opacity: 1 },
    },
    statsZoom: 7,               // tiles read once at this zoom to get every town's values
  },

  // Outline of the area of interest: a dark line above the towns and the
  // flood zones, below the basemap labels. Always on. width: [zoom, px] stops.
  aoiOutline: {
    source: 'aoi_outline',
    color: '#111111',
    width: [[6, 2.5], [14, 3.5]],
    opacity: 1,
    legend: 'Area of interest',
  },

  // Town panel: click a town to open it. It sits at the top of the controls
  // column on a wide screen and is a bottom sheet on a phone (phoneMedia is the
  // same width as the @media rule in css/style.css). Numbers come from the
  // town's own tile attributes (towns.pmtiles). {band} in a text is replaced by
  // the label of the band chosen on the map; {ref_date}, {first_date} and
  // {since_year} by the dates in the not-assigned file.
  townPanel: {
    phoneMedia: '(max-width: 720px)',
    emptyHint: 'Click a town on the map, or pick one from the ranked list, to see its flood exposure and insurance.',
    closeText: '×',
    closeLabel: 'Close town details',
    selection: { color: '#1d2733', width: 3.2, opacity: 0.95 },   // outline of the selected town
    // unit_kind -> a line under the name (government units need none)
    kindNotes: {
      statistical: 'A statistical area, not a government.',
      administrative: 'An administrative area.',
      other: 'Not a municipal government.',
    },

    // Facts about the whole town, in order. format: int | usd.
    facts: [
      { label: 'Buildings', column: 'buildings_all', format: 'int' },
      { label: 'People at night', column: 'people_all', format: 'int' },
      { label: 'Structure value', column: 'value_all', format: 'usd' },
    ],

    // Table of the three bands. A row is a band; each column is a measure
    // (columns <measure>_100, <measure>_add500, <measure>_500).
    bands: {
      heading: 'Flood exposure',
      caption: 'Buildings, homes, structure value and people in each flood band',
      bandColumn: 'Band',
      rowHint: 'Select a band to show it on the map.',
      columns: [
        { label: 'Buildings', measure: 'buildings', format: 'int' },
        { label: 'Homes', measure: 'res_buildings', format: 'int' },
        { label: 'Value', measure: 'value', format: 'usd' },
        { label: 'People', measure: 'people', format: 'int' },
      ],
    },

    // The selected band as a share of the town (the *_share columns)
    shares: {
      heading: 'In the {band}, as a share of the town',
      rows: [
        { label: 'Buildings', measure: 'buildings', total: 'buildings_all', format: 'int' },
        { label: 'People at night', measure: 'people', total: 'people_all', format: 'int' },
        { label: 'Structure value', measure: 'value', total: 'value_all', format: 'usd' },
      ],
      over65: { label: 'People 65 and over at night', measure: 'people_o65', format: 'int' },
      none: 'Not available',
      note: 'Buildings are counted if any part of the outline touches the zone. People are modeled 2 AM estimates and value is a modeled estimate, not an assessed value.',
    },

    // Further sections, in order. rows(p, f, x) returns [[label, text]]:
    // p the town's attributes; f the formatters (int, usd, pct1, pct1s,
    // ratio1); x { refDate, firstDate, sinceYear } as short texts (the dates
    // are 'the reference date' and so on until the file has loaded).
    sections: [
      { heading: 'Flood insurance: NFIP policies in force',
        rows(p, f, x) {
          const has = (v) => v !== undefined && v !== null && v !== '';
          const lines = [];
          lines.push(['On ' + x.refDate, f.int(p.policies_ref || 0) + ' policies']);
          lines.push(['Rated in the 100-year zone', f.int(p.policies_sfha_ref || 0)]);
          if (has(p.policies_per_100_buildings_100)) {
            const r = Number(p.policies_per_100_buildings_100);
            lines.push(['Per 100 buildings in the 100-year zone',
              f.ratio1(r) + (r >= 100 ? ': many policies per building, not full coverage' : '')]);
          } else {
            lines.push(['Per 100 buildings in the 100-year zone',
              'Not shown: ' + f.int(p.buildings_100 || 0) + ' buildings in the zone (fewer than 50), ' + f.int(p.policies_sfha_ref || 0) + ' policies']);
          }
          const change = (Number(p.policies_ref) || 0) - (Number(p.policies_first) || 0);
          const sign = change > 0 ? '+' : change < 0 ? '−' : '';
          const move = f.int(p.policies_first || 0) + ' to ' + f.int(p.policies_ref || 0) + ' (' + sign + f.int(Math.abs(change));
          lines.push(['Change since ' + x.firstDate, has(p.policies_change_pct)
            ? move + ', ' + f.pct1s(p.policies_change_pct) + ')'
            : move + '; no percentage: fewer than 50 policies at the start)']);
          return lines;
        },
        notes: [
          'A policy is an insured unit, not a building: a condominium building can have many, and some policies cover only contents or commercial buildings. More than 100 per 100 buildings means many policies per building, not full coverage. This is not the share of buildings insured.',
          'Policies are placed by census tract and split across the towns by where the buildings are, so town numbers are estimates. The first date may be low by about 1%.',
        ] },
      { heading: 'Flood claims',
        rows(p, f, x) {
          const has = (v) => v !== undefined && v !== null && v !== '';
          const lines = [];
          lines.push(['All years', f.int(p.claims_all || 0) + ' claims, ' + f.usd(p.paid_all || 0) + ' paid']);
          lines.push(['Since ' + x.sinceYear, f.int(p.claims_since || 0) + ' claims, ' + f.usd(p.paid_since || 0) + ' paid'
            + (has(p.paid_since_per_building) ? ' (' + f.usd(p.paid_since_per_building) + ' per building)' : '')]);
          lines.push(['Largest year', has(p.top_year) ? Math.round(Number(p.top_year)) + ', ' + f.usd(p.top_year_paid || 0) + ' paid' : 'No claims']);
          return lines;
        },
        notes: [
          'Dollars are as paid, not adjusted for inflation. One storm can dominate a town. Claims count every filed claim, including those that paid nothing.',
        ] },
    ],
  },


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

  // NSI structure popup (a point).
  structurePopup: {
    rows(p, f) {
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
      if (has(p.val_struct)) lines.push(['Structure value', f.usd(p.val_struct) + ' (USACE modeled estimate)']);
      pair('Night population (2 AM)', p.pop2amu65, p.pop2amo65);
      pair('Day population (2 PM)', p.pop2pmu65, p.pop2pmo65);
      return { title: 'NSI structure (point)', lines };
    },
  },

  // Ranked list of towns, under the town panel. It ranks by the measure and
  // band chosen on the map and is a second way to pick a town: each entry is a
  // button. {metric}, {band}, {n}, {total}, {name} are replaced.
  ranking: {
    heading: 'Rank towns',
    intro: 'Ranked by {metric}{band}. Choose a town to open its details.',
    bandPart: ', {band}',
    introAsc: 'Smallest first (the steepest fall).',
    count: '{n} towns have any in this band.',
    countFixed: '{n} of {total} towns have a value.',
    listLabel: 'Towns ranked by {metric}{band}',
    empty: 'No town has any in this band.',
    notShown: 'Not shown',
    announce: 'Selected {name}.',
    openOnPhone: false,
    // Under the list: what could not be placed in a town (see the not-assigned file)
    notAssigned: 'Not placed in a town: {claims} claims ({paid} paid, all years); {policies_first} policies on {first_date}, {policies_ref} on {ref_date}. These have no shape on the map; see About.',
    notAssignedFailed: 'The file of records not placed in a town did not load.',
  },


  // About dialog. Each section has a heading, paragraphs (strings) and
  // optionally links: [{ label, url }] shown as a list under the paragraphs.
  // {ref_date}, {first_date} and {since_year} are replaced by the dates in the
  // not-assigned file. A section with perCounty also lists one line for each
  // county row of that file ({name}, {claims_all}, {paid_all}, {policies_first},
  // {policies_ref}).
  about: {
    button: 'About',
    title: 'About this map',
    closeText: '×',
    closeLabel: 'Close the About panel',
    sections: [
      { heading: 'What it shows', paragraphs: [
        'How many buildings, how much structure value and how many people are in each flood zone, town by town (Census county subdivisions), beside how many NFIP flood insurance policies are in force and what flood claims have paid. Click a town, or pick one from the ranked list, to see its numbers.',
        'The code behind it works for any area of interest: the area is set in one configuration file, and Rhode Island is the worked example shown here.',
      ] },
      { heading: 'How to read the map', paragraphs: [
        'The three flood bands. 100-year is the FEMA special flood hazard area (a 1 percent chance of flooding in any year). Additional risk is the area outside it that would flood in a 500-year flood (the 0.2 percent annual chance zone, including areas protected by levees). 500-year is the two together.',
        'Colors. Choose what to color by under Measure. The default is each town’s share of its own buildings, so a large town and a small one can be compared; the count measures follow the size of the town and show where the most buildings or people are. The fill fades out as you zoom in and is gone by zoom 14, leaving the outlines so the buildings and imagery show; zoom out to see it. The three flood bands share one color scale, with breaks taken from the 500-year values, so the same color means the same amount in all three. The insurance and claims measures do not depend on the flood band.',
        'Hatched towns have no value for the measure shown: fewer than 50 buildings in the 100-year zone for the policy ratio, and fewer than 50 policies at the start for the change in policies. The counts are always in the town panel.',
        'Policies per 100 buildings. A policy is an insured unit, not a building: a condominium building can hold many, some policies cover only contents, and some cover commercial buildings. So a ratio of 100 or more means many policies per building, not full coverage. It is not the share of buildings or households insured, and no count of uninsured buildings or people is given. A policy’s zone is the zone it was rated in, not today’s map.',
        'Town numbers are estimates. The flood insurance data have no street addresses. Policies and claims are located by census block group, and each is split across the towns of its census tract by where the tract’s buildings are. So town figures can be fractional (shown rounded) and are not exact counts.',
        'Buildings and NSI points. Building outlines (zoom 13 and closer) are colored by the flood band of the outline, using FEMA’s rule: a building is in a flood zone if any part of it touches the zone, however small the overlap. The town numbers count buildings the same way, so they match the outlines. Value and people come from the NSI points linked to those buildings. NSI points (zoom 11 and closer, off by default) mark one spot for each structure, usually inside its building, so a building that only touches a zone at a corner is outside by its point. Grey outlines have no NSI point: they are counted as buildings but add no value or people.',
      ] },
      { heading: 'Flood insurance and claims', paragraphs: [
        'Source: FEMA, OpenFEMA NFIP Redacted Policies and Redacted Claims (v3), for the area’s state. Policies in force are policy terms in effect on a date: effective on or before it, ending after it, and not cancelled by it, counted by the number of policies each term stands for. The latest date shown is {ref_date}, the last month-end the policy file covers (FEMA’s file runs about six weeks behind). The first date is {first_date}, the first year-end with a full year of earlier terms behind it; it may be low by about 1 percent.',
        'Claims are all claims filed with a loss in the years shown, including those that paid nothing. Dollars are as paid, in the year of the claim, not adjusted for inflation, so years are not comparable. “Since” means since {since_year}. Latitude and longitude in the claims file are rounded to 0.1 degree, so claims cannot be placed from them.',
      ] },
      { heading: 'Not placed in a town', paragraphs: [
        'Some policies and claims have a county but not a census tract that could be split across towns (older tract codes, or no block group). They are not spread across towns: they are counted for the county only, and have no shape on the map. Records with no county at all, or in a county outside the area, are in no total (about 1 percent of the claims in Rhode Island).',
      ], perCounty: '{name}: {claims_all} claims, {paid_all} paid (all years); {policies_first} policies on {first_date}, {policies_ref} on {ref_date}.' },
      { heading: 'Data and vintages', paragraphs: [
        'Structures, value and population: USACE National Structure Inventory (NSI), 2026 release. Value is a modeled depreciated replacement cost without land, not an assessed or market value. Population is a modeled estimate for 2 AM (night) and 2 PM (day), split into under 65 and aged 65 and over; the map uses the night figures.',
        'Building outlines: USA Structures (FEMA and Oak Ridge National Laboratory). In Rhode Island about 79 percent are mapped from 2025 imagery, and the rest from older imagery, mostly 2011 and 2019, so newer buildings may be missing. Outlines are approximate and can be offset by a few metres from the imagery. Each NSI point is linked to the outline that contains it or, failing that, the nearest one within 20 metres.',
        'Flood zones: FEMA National Flood Hazard Layer, as published when the data was last pulled.',
        'Towns: US Census Bureau cartographic boundary county subdivisions. They are generalized and clipped to the shoreline, so they are for drawing and for assigning buildings, not for measuring.',
        'Imagery (under Basemap): USGS Imagery Only from The National Map, built from USDA and USGS orthoimagery. Image dates and detail vary by place. It is shown up to zoom 16, the most detail the service has; beyond that it fades out and the street map shows instead.',
        'Basemap: OpenFreeMap, OpenMapTiles and OpenStreetMap. Auto (the default) shows the Light map zoomed out and the Streets map from zoom 13, where buildings appear; Light, Streets and Imagery fix the choice at every zoom. Some sources refresh nightly and others by hand (NSI, USA Structures), and these web layers are exported by hand, so they can be older than the sources.',
      ] },
      { heading: 'Limits', paragraphs: [
        'These are screening-level estimates, not a vetted risk assessment. The NSI is meant for screening and regional analysis, so read the town totals rather than single structures. Values are not market values and tend to run low, population is modeled from census blocks and leaves out visitors and people outdoors, and mobile homes may be undercounted. Flood zones are regulatory maps, not a forecast of any one storm, and a structure outside the flood bands can still flood. Insurance counts are not a measure of who is protected.',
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
  //   layers         MapLibre layer specs (the source is added for you)
  //   belowLabels    draw under the basemap's place names
  //   aboveSelected  draw above the selected-town outline
  //   legend         rows shown while the overlay is on (kind: swatch|circle)
  //   popup          optional: the name of a popup builder in this file (clicking a
  //                  feature of the overlay's layers opens it)
  overlays: [
    {
      id: 'flood_zones',
      label: 'Flood zones',
      source: 'flood_zones',
      defaultOn: false,
      belowLabels: true,
      aboveSelected: false,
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
      aboveSelected: false,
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
      aboveSelected: true,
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
  ],
};
