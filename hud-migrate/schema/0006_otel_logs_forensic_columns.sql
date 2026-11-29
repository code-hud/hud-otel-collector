-- +goose Up
-- +goose NO TRANSACTION
-- +goose ENVSUB ON

-- The forensic attributes the dashboards filter and join on (endpoints by env, service and flow), as columns, so a
-- query reads them without the whole LogAttributes map. Named like ClickStack's __hdx_materialized_* columns, which
-- HyperDX hides in its row panel. Filled on insert; rows from before the columns existed compute them on read.
-- Not in the sort key: ClickHouse doesn't let an existing table's sort key take a column computed from other columns.

ALTER TABLE ${DATABASE}.otel_logs
    ADD COLUMN IF NOT EXISTS `__hdx_materialized_code.flow.name` String MATERIALIZED LogAttributes['code.flow.name']
        COMMENT 'Copy of log attribute code.flow.name: the flow key of a forensic, as in endpoints.flow' CODEC(ZSTD(3)),
    ADD COLUMN IF NOT EXISTS `__hdx_materialized_hud.forensic.type` LowCardinality(String)
        MATERIALIZED LogAttributes['hud.forensic.type']
        COMMENT 'Copy of log attribute hud.forensic.type: error, duration or baseline, empty for plain logs' CODEC(ZSTD(3)),
    ADD COLUMN IF NOT EXISTS `__hdx_materialized_issue.fingerprint` String MATERIALIZED LogAttributes['issue.fingerprint']
        COMMENT 'Copy of log attribute issue.fingerprint: the investigation, as in endpoint_counters.fingerprint' CODEC(ZSTD(3));
