-- +goose Up
-- +goose NO TRANSACTION
-- +goose ENVSUB ON

-- Deployments and function versions, like Hud's Deployments and FunctionVersions: one row per deployment or version
-- once merged, kept past the 90 days of the hourly tables. AggregatingMergeTree like endpoints and functions: read
-- with min(first_seen), max(last_seen) (and argMinMerge(first_deployment)) grouped by the key.
-- A deployment is the resource attribute deployment.id, which the SDK doesn't set from HUD_DEPLOYMENT_ID: the app sets
-- it in OTEL_RESOURCE_ATTRIBUTES (deployment.id=<commit sha>). Sessions without one have no deployment row, and their
-- function versions have first_deployment ''.
-- A function version is its hud.function.content_hash, the CRC32 of its source, the hash Hud's function versions
-- have. Only called functions send metrics, so a version is first seen at its first call, not when it was declared.

CREATE TABLE IF NOT EXISTS ${DATABASE}.deployments
(
    env LowCardinality(String) COMMENT 'Resource attribute deployment.environment.name',
    service LowCardinality(String) COMMENT 'Resource attribute service.name',
    deployment String COMMENT 'Resource attribute deployment.id, usually the commit SHA',
    first_seen SimpleAggregateFunction(min, DateTime)
        COMMENT 'Start of the earliest session of the deployment (process.uptime time minus its value), second precision',
    last_seen SimpleAggregateFunction(max, DateTime)
        COMMENT 'Latest process.uptime point of any session of the deployment, second precision'
)
ENGINE = AggregatingMergeTree
ORDER BY (env, service, deployment)
TTL last_seen + toIntervalDay(365)
SETTINGS non_replicated_deduplication_window = 10000,
    replicated_deduplication_window = 10000
COMMENT 'Every deployment (deployment.id) of a service seen in the last 365 days, one row per env, service and deployment once merged: when its first session started and when it last reported. Read with min(first_seen) and max(last_seen). Filled by deployments_mv.';

CREATE TABLE IF NOT EXISTS ${DATABASE}.function_versions
(
    env LowCardinality(String) COMMENT 'Resource attribute deployment.environment.name',
    service LowCardinality(String) COMMENT 'Resource attribute service.name',
    function String COMMENT 'code.function.name: the function',
    file LowCardinality(String) COMMENT 'code.file.path: source file of the function',
    content_hash String COMMENT 'hud.function.content_hash: CRC32 of the function source, the version',
    first_seen SimpleAggregateFunction(min, DateTime)
        COMMENT 'Earliest code.function.calls point of the version (end of its export interval), second precision',
    last_seen SimpleAggregateFunction(max, DateTime)
        COMMENT 'Latest code.function.calls point of the version, second precision',
    first_deployment AggregateFunction(argMin, String, DateTime)
        COMMENT 'State of the deployment.id of the earliest call: the deployment that introduced the version, empty when it had none (read with argMinMerge)'
)
ENGINE = AggregatingMergeTree
ORDER BY (env, service, function, file, content_hash)
TTL last_seen + toIntervalDay(180)
SETTINGS non_replicated_deduplication_window = 10000,
    replicated_deduplication_window = 10000
COMMENT 'Every function version (content hash, per function and file) seen in the last 180 days, one row per env, service, function, file and content hash once merged: its first and last call and the deployment of its first call. Read with min(first_seen), max(last_seen) and argMinMerge(first_deployment). Filled by function_versions_mv.';

CREATE MATERIALIZED VIEW IF NOT EXISTS ${DATABASE}.deployments_mv TO ${DATABASE}.deployments
DEFINER = CURRENT_USER SQL SECURITY DEFINER AS
SELECT ResourceAttributes['deployment.environment.name'] AS env, ServiceName AS service,
    ResourceAttributes['deployment.id'] AS deployment,
    min(TimeUnix - toUInt32(Value)) AS first_seen, max(TimeUnix) AS last_seen
FROM ${DATABASE}.otel_metrics_gauge
WHERE MetricName = 'process.uptime' AND deployment != ''
GROUP BY env, service, deployment
COMMENT 'Writes every deployment that sends process.uptime (otel_metrics_gauge) to deployments, with its session start (time minus uptime).';

CREATE MATERIALIZED VIEW IF NOT EXISTS ${DATABASE}.function_versions_mv TO ${DATABASE}.function_versions
DEFINER = CURRENT_USER SQL SECURITY DEFINER AS
SELECT ResourceAttributes['deployment.environment.name'] AS env, ServiceName AS service,
    Attributes['code.function.name'] AS function, Attributes['code.file.path'] AS file,
    Attributes['hud.function.content_hash'] AS content_hash,
    min(TimeUnix) AS first_seen, max(TimeUnix) AS last_seen,
    argMinState(ResourceAttributes['deployment.id'], TimeUnix) AS first_deployment
FROM ${DATABASE}.otel_metrics_sum
WHERE MetricName = 'code.function.calls' AND content_hash != ''
GROUP BY env, service, function, file, content_hash
COMMENT 'Writes every function version that sends code.function.calls (otel_metrics_sum) to function_versions, with the deployment of its earliest call.';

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
