#requires -Version 7.0
param([Parameter(Mandatory)][string]$AssemblyPath)
$ErrorActionPreference = 'Stop'
Add-Type -LiteralPath $AssemblyPath
Add-Type -Path "$PSScriptRoot/../scripts/RoySql.cs" -ReferencedAssemblies (@([IO.Directory]::GetFiles("$PSHOME/ref", '*.dll')) + (Resolve-Path -LiteralPath $AssemblyPath).Path)
$samples = [ordered]@{
    aggregation = @'
SELECT p.category_id, c.category_name,
COUNT(DISTINCT p.product_id) AS total_products,
SUM(oi.quantity * oi.unit_price) AS total_revenue,
ROUND(AVG(oi.unit_price), 2) AS avg_item_price,
CASE WHEN SUM(oi.quantity * oi.unit_price) > 100000 THEN 'High Performing'
WHEN SUM(oi.quantity * oi.unit_price) BETWEEN 50000 AND 100000 THEN 'Mid Performing'
ELSE 'Low Performing' END AS performance_tier
FROM products p LEFT JOIN categories c ON p.category_id = c.id
INNER JOIN order_items oi ON p.product_id = oi.product_id
INNER JOIN orders o ON oi.order_id = o.id
WHERE o.order_status IN ('SHIPPED', 'DELIVERED') AND o.created_at >= '2025-01-01'
GROUP BY p.category_id, c.category_name HAVING COUNT(DISTINCT p.product_id) >= 5
ORDER BY total_revenue DESC;
'@
    windows = @'
WITH MonthlySales AS (
SELECT DATE_TRUNC('month', order_date) AS sales_month, customer_id,
SUM(net_amount) AS monthly_spend,
ROW_NUMBER() OVER (PARTITION BY DATE_TRUNC('month', order_date) ORDER BY SUM(net_amount) DESC) AS spender_rank
FROM customer_orders WHERE is_cancelled = FALSE GROUP BY 1, 2
), TopCustomers AS (
SELECT sales_month, customer_id, monthly_spend FROM MonthlySales WHERE spender_rank <= 10
)
SELECT tc.sales_month, tc.customer_id, tc.monthly_spend,
LAG(tc.monthly_spend, 1) OVER (PARTITION BY tc.customer_id ORDER BY tc.sales_month) AS prev_month_spend,
LEAD(tc.monthly_spend, 1) OVER (PARTITION BY tc.customer_id ORDER BY tc.sales_month) AS next_month_spend
FROM TopCustomers tc ORDER BY tc.sales_month DESC, tc.monthly_spend DESC;
'@
    ddl = @'
CREATE TABLE inventory_audit_log (
log_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
product_sku VARCHAR(50) NOT NULL,
warehouse_id INT NOT NULL,
old_quantity INT NOT NULL CHECK (old_quantity >= 0),
new_quantity INT NOT NULL CHECK (new_quantity >= 0),
change_reason VARCHAR(255) DEFAULT 'ROUTINE_ADJUSTMENT',
adjusted_by VARCHAR(100) NOT NULL,
created_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP,
CONSTRAINT fk_inventory_warehouse FOREIGN KEY (warehouse_id) REFERENCES warehouses (id)
ON DELETE RESTRICT ON UPDATE CASCADE
);
CREATE INDEX idx_inventory_audit_sku_date ON inventory_audit_log (product_sku, created_at DESC);
'@
    operators = @'
-- Test case for inline comments and mixed casing
SeLeCt -- Trailing column comment
tbl.id AS [User ID], /* Block comment test */
tbl.details->>'email' AS email_address,
ARRAY_AGG(tbl.tags) FILTER (WHERE tbl.tags IS NOT NULL) AS tag_list,
COALESCE(tbl.updated_at, tbl.created_at, '1970-01-01 00:00:00+00') AS effective_date
FROM "Audit"."UserLogs" tbl
WHERE tbl.payload LIKE '%"status": "error"%'
AND tbl.created_at BETWEEN TIMESTAMP '2026-01-01 00:00:00' AND CURRENT_TIMESTAMP
GROUP BY tbl.id, tbl.details->>'email', tbl.updated_at, tbl.created_at;
'@
    limit = "select u.id, u.first_name from users u where u.status='COMPLETED' order by u.id limit 50;"
    single = "select coalesce(a, b) from t limit 1;"
    nested = "select (select a, b from t limit 1), c from u limit 2;"
    nestedSingle = "select (select a, b from t limit 1) from u limit 2;"
    review = "select u.id,u.first_name,u.last_name,o.order_date,o.total_amount from users u inner join orders o on u.id=o.user_id where o.status='COMPLETED' and o.order_date>='2026-01-01' order by o.total_amount desc limit 50;"
    incomplete = 'select from'
    unclosed = "select 'unterminated"
    identifiers = 'select Limit, Zone, False, dbo.DATE_TRUNC(d), [FALSE] from t'
    comments = "-- keep SELECT FROM`r`nselect a, -- next`r`nb from t limit 2; /* END */"
    punctuation = "select details->>'x', payload#>>'{a}', name::text, - -2, 'a`nb' from t limit 4;"
    pseudocode = 'select something from wherever MAGIC THING happens limit 1'
}
$passed = 0
foreach ($sample in $samples.GetEnumerator()) {
    $warning = $null
    $actual = [RoySql]::Format($sample.Value, $false, [ref]$warning)
    $secondWarning = $null
    $second = [RoySql]::Format($actual, $false, [ref]$secondWarning)
    if ($second -cne $actual) { throw "$($sample.Key) not idempotent:`n$actual`nSECOND:`n$second" }
    switch ($sample.Key) {
        aggregation {
            if ($actual -notmatch 'case\r?\n {8}when' -or $actual -match 'inner join' -or $actual -notmatch '\r?\n {4}left join' -or $warning) { throw 'aggregation layout failed' }
        }
        windows {
            if ($actual -cnotmatch 'date_trunc\(' -or $actual -cnotmatch 'is_cancelled = false' -or $actual -notmatch '\), TopCustomers as \(') { throw 'window/CTE style failed' }
        }
        ddl { if (!$warning -or !$actual.Contains('ROUTINE_ADJUSTMENT') -or $actual -notmatch '\r?\n {4}, product_sku') { throw 'DDL fallback failed' } }
        operators { if (!$warning -or $actual -notmatch "->>\s*'email'" -or !$actual.Contains('"Audit"."UserLogs"') -or !$actual.Contains('/* Block comment test */') -or $actual -notmatch '\r?\n {6}tbl.id') { throw "operator/comment retention failed: $warning`n$actual" } }
        limit { if (!$warning -or $actual -notmatch 'limit\r?\n {4}50' -or $actual -match 'top' -or $actual -notmatch 'select\r?\n {6}u.id\r?\n {4}, u.first_name') { throw 'LIMIT layout failed' } }
        single { if (!$warning -or $actual -notmatch 'select\r?\n {4}coalesce\(a, b\)') { throw 'function comma padded a single projection' } }
        nested { if (!$warning -or $actual -notmatch 'select\r?\n {6}\(' -or $actual -notmatch 'select\r?\n {14}a\r?\n {12}, b' -or $actual -notmatch '\r?\n {4}, c') { throw "nested projection alignment failed:`n$actual" } }
        nestedSingle { if (!$warning -or $actual -notmatch 'select\r?\n {4}\(' -or $actual -notmatch 'select\r?\n {14}a\r?\n {12}, b') { throw 'nested commas padded a single outer projection' } }
        review { if (!$warning -or $actual -notmatch 'select\r?\n {6}u.id\r?\n {4}, u.first_name' -or $actual -notmatch '\r?\n {4}, o.total_amount' -or !$actual.Contains("'COMPLETED'")) { throw 'review query alignment or literal retention failed' } }
        unclosed { if ($actual -cne $sample.Value -or $warning -notmatch 'preserved unchanged') { throw 'unclosed literal was damaged' } }
        identifiers { if (!$actual.Contains('Limit') -or !$actual.Contains('Zone') -or !$actual.Contains('False') -or !$actual.Contains('dbo.DATE_TRUNC')) { throw 'identifiers changed' } }
        punctuation { if ($actual -notmatch "#>>\s*'\{a\}'" -or $actual -notmatch '::\s*text' -or $actual -notmatch '- -\s*2') { throw "punctuation changed:`n$actual" } }
    }
    $passed++
}

# GO only separates batches when it has a line to itself, so it must keep that line.
# $Separators is how many output lines must start with go; $Keep must survive byte for byte.
$failures = [Collections.Generic.List[string]]::new()
function Test-Lines([string]$Name, [string]$Sql, [int]$Separators, [string[]]$Keep, $Expected = $null) {
    $warning = $null
    $actual = [RoySql]::Format($Sql, $false, [ref]$warning)
    $problem = $null
    $lines = @($actual -split '\r?\n')
    $starts = @($lines | Where-Object { $_ -match '^\s*go\b' })
    $alone = @($lines | Where-Object { $_ -match '^go( \d+)?( *(--.*|/\*.*\*/))?$' })
    if ($starts.Count -ne $Separators) { $problem = "expected $Separators lines starting with go, found $($starts.Count)" }
    elseif ($Separators -gt 0 -and $alone.Count -lt 1) { $problem = 'go shares its line' }
    foreach ($text in $Keep) { if (!$problem -and !$actual.Contains($text)) { $problem = "lost: $text" } }
    if (!$problem -and $null -ne $Expected -and $actual -cne $Expected) { $problem = 'layout differs' }
    if (!$problem -and $Sql.Contains("`r`n") -and $actual -match '(?<!\r)\n') { $problem = 'CRLF input gained a bare LF' }
    if (!$problem -and !$Sql.Contains("`r") -and $actual.Contains("`r")) { $problem = 'LF input gained a CR' }
    if (!$problem) {
        $again = [RoySql]::Format($actual, $false, [ref]$warning)
        if ($again -cne $actual) { $problem = "not idempotent, second pass:`n$again" }
    }
    if ($problem) { $failures.Add("$Name : $problem`n$actual") } else { $script:passed++ }
}
function Lines([string[]]$Text, [string]$Newline = "`n") { ($Text -join $Newline) + $Newline }

Test-Lines 'GO between two statements' "create table t (a int)`nGO`ncreate index ix on t (a)`nGO" 2 @('ix', '(a)') (Lines 'create table t (', '    a int', ')', 'go', 'create index ix on t (a)', 'go')
Test-Lines 'GO after USE' "use sample`nGO`nselect a from t" 1 @('use sample') (Lines 'use sample', 'go', 'select', '    a', 'from', '    t')
Test-Lines 'GO after a call is not an argument' "exec widget_load`nGO" 1 @('widget_load') (Lines 'exec widget_load', 'go')
Test-Lines 'GO after a semicolon' "update t set a = 1;`nGO`nexec widget_load`nGO" 2 @('widget_load') (Lines 'update t set a = 1;', '', 'go', 'exec widget_load', 'go')
Test-Lines 'GO with a count' "insert into t (a) values (1)`nGO 5`nselect a from t" 1 @('go 5', 'values (1)')
Test-Lines 'GO with a count between queries' "select 1`nGO 5`nselect 2" 1 @('go 5') (Lines 'select', '    1', 'go 5', 'select', '    2')
Test-Lines 'lowercase go' "delete from t`ngo`ndelete from u" 1 @('t', 'u')
Test-Lines 'indented GO' "delete from t`n  GO`ndelete from u" 1 @()
Test-Lines 'GO with a comment, between statements' "delete from t`nGO -- next Batch`ndelete from u" 1 @('go -- next Batch')
Test-Lines 'GO with a comment, between queries' "select 1`nGO -- next Batch`nselect 2" 1 @('go -- next Batch')
Test-Lines 'GO with a block comment' "delete from t`nGO /* next Batch */`ndelete from u" 1 @('go /* next Batch */')
Test-Lines 'GO first and last' "GO`ndelete from t`nGO" 2 @() (Lines 'go', 'delete', 'from', '    t', 'go')
Test-Lines 'GO first and last around a query' "GO`nselect 1`nGO" 2 @() (Lines 'go', 'select', '    1', 'go')
Test-Lines 'only GO' 'GO' 1 @() (Lines 'go')
Test-Lines 'consecutive GO' "delete from t`nGO`nGO`ndelete from u" 2 @()
Test-Lines 'go inside a string' "update t set a = 'GO' where b = 'let it go'" 0 @("'GO'", "'let it go'")
Test-Lines 'go on its own line inside a string' "update t set a = 'first`nGO`nlast'" 1 @("'first`nGO`nlast'")
Test-Lines 'go as a quoted name' "select [go], [GO] from [Go] limit 1" 0 @('[go]', '[GO]', '[Go]')
Test-Lines 'go inside longer names' "update gopher set Cargo = 1, GoLive = 2 where ago = 3" 0 @('gopher', 'Cargo', 'GoLive', 'ago')
Test-Lines 'go inside a line comment' "delete from t -- then GO`nwhere a = 1" 0 @('-- then GO')
Test-Lines 'go on its own line inside a block comment' "delete from t /* first`nGO`nlast */ where a = 1" 1 @("/* first`nGO`nlast */")
Test-Lines 'go as a name in mid line' 'select 1 go' 0 @('go')
Test-Lines 'CRLF script with GO' "create table t (a int)`r`nGO`r`ncreate index ix on t (a)`r`nGO`r`n" 2 @('ix') (Lines 'create table t (', '    a int', ')', 'go', 'create index ix on t (a)', 'go' "`r`n")
Test-Lines 'CRLF queries with GO' "select 1`r`nGO`r`nselect 2`r`n" 1 @() (Lines 'select', '    1', 'go', 'select', '    2' "`r`n")
Test-Lines 'CRLF script with a counted GO' "select 1`r`nGO 5`r`nselect 2`r`n" 1 @('go 5') (Lines 'select', '    1', 'go 5', 'select', '    2' "`r`n")
# The same holds for a SQLCMD command, a MySQL # comment and DELIMITER.
Test-Lines 'SQLCMD commands keep their lines' ":setvar Name widget`n:r Other.sql`nupdate t set a = 1" 0 @() (Lines ':setvar Name widget', ':r Other.sql', 'update t set a = 1')
Test-Lines 'a # comment does not swallow the next line' "# Note FROM here`nupdate t set a = 1`n#second`nupdate t set a = 2" 0 @() (Lines '# Note FROM here', 'update t set a = 1', '#second', 'update t set a = 2')
Test-Lines 'DELIMITER keeps its line' "DELIMITER //`nupdate t set a = 1//" 0 @() (Lines 'DELIMITER //', 'update t set a = 1//')
Test-Lines 'a temp table at a line start is still laid out' "select a from`n#temp x`nwhere a = 1 limit 1" 0 @('#temp x') (Lines 'select', '    a', 'from', '    #temp x', 'where', '    a = 1', 'limit', '    1')
# A comment written after code on a line belongs to that line.
Test-Lines 'trailing line comments stay with their statement' "update t set a = 1; -- Why one`nupdate t set a = 2; -- Why two" 0 @() (Lines 'update t set a = 1; -- Why one', '', 'update t set a = 2; -- Why two')
Test-Lines 'trailing block comment stays with its statement' "update t set a = 1; /* Why one */`nupdate t set a = 2;" 0 @() (Lines 'update t set a = 1; /* Why one */', '', 'update t set a = 2;')
Test-Lines 'a comment on its own line stays above the next statement' "update t set a = 1;`n-- About two`nupdate t set a = 2;" 0 @() (Lines 'update t set a = 1;', '', '-- About two', 'update t set a = 2;')
Test-Lines 'a clause after a trailing comment keeps its indent' "select a -- First`nfrom t -- Second`nwhere a = 1 -- Third`nlimit 1" 0 @() (Lines 'select', '    a -- First', 'from', '    t -- Second', 'where', '    a = 1 -- Third', 'limit', '    1')
Test-Lines 'UNION ALL stays together' "select a from t union all select b from u" 0 @() (Lines 'select', '    a', 'from', '    t', 'union all', 'select', '    b', 'from', '    u')
Test-Lines 'UNION ALL split over lines is rejoined' "select a from t`nUNION`nALL`nselect b from u" 0 @() (Lines 'select', '    a', 'from', '    t', 'union all', 'select', '    b', 'from', '    u')
Test-Lines 'plain UNION keeps its own line' "select a from t union select b from u" 0 @() (Lines 'select', '    a', 'from', '    t', 'union', 'select', '    b', 'from', '    u')
if ($failures.Count) { throw "$($failures.Count) line checks failed:`n" + ($failures -join "`n---`n") }
"$passed feedback checks passed"
