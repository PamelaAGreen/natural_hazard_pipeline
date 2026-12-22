# Rules for the web export (no-fuss edition)

These add to rules/01-rules.md.

```
# Web export rules. Short list. Follow all of them.

1. Web layers come only from lake tables: gold, plus silver for reference
   layers such as flood zones and gauges. Never from bronze or raw files.

2. Only the columns listed in configs/_web.yaml. The config selects and
   rounds; every rule (bands, groups, filters for totals) stays in
   transform/.

3. Output is PMTiles and JSON, in web/data/. This is the one exception to
   rule 5 in rules/01-rules.md, for files meant for the browser.
   FlatGeobuf intermediates go only in data/_tmp/.

4. Exports run by hand, with scripts/10_export_web.sh or the
   10-export-web-layers skill. Never in the nightly flow.

5. A file goes into web/data/ only after its checks pass. Tiles are
   committed only with my word.
```
