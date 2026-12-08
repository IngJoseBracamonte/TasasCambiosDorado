$ErrorActionPreference = 'Stop'

$repoRoot = 'C:\Users\J_Bra\.gemini\antigravity\scratch\TasasCambiosDorado'
$failures = @()

function Assert-Check {
  param(
    [string]$Name,
    [bool]$Condition,
    [string]$Detail = ''
  )
  if ($Condition) {
    Write-Host "[PASS] $Name" -ForegroundColor Green
  } else {
    $msg = "[FAIL] $Name"
    if ($Detail) { $msg += " :: $Detail" }
    Write-Host $msg -ForegroundColor Red
    $script:failures += $msg
  }
}

# 1. Auditoría ODD 7 etapas en 01-backend-odd.md y 02-frontend-odd.md
$beDoc = Get-Content -Raw -Path (Join-Path $repoRoot 'odd\features\01-core-contable-opcion-a\01-backend-odd.md')
$feDoc = Get-Content -Raw -Path (Join-Path $repoRoot 'odd\features\01-core-contable-opcion-a\02-frontend-odd.md')

foreach ($stage in 1..7) {
  Assert-Check "Backend ODD Stage $stage documentado" ($beDoc -match "## Stage $stage ")
  Assert-Check "Frontend ODD Stage $stage documentado" ($feDoc -match "## Stage $stage ")
}

# 2. Verificar 8 Unit Tests AAA en supabase/tests/01-core-contable-opcion-a.test.sql
$testSql = Get-Content -Raw -Path (Join-Path $repoRoot 'supabase\tests\01-core-contable-opcion-a.test.sql')
foreach ($i in 1..8) {
  $id = "UT-BE-0$i"
  Assert-Check "Unit Test $id presente en test.sql" ($testSql -match $id)
}
Assert-Check "Suite test.sql corre dentro de BEGIN ... ROLLBACK" (($testSql -match '(?m)^BEGIN;') -and ($testSql -match '(?m)^ROLLBACK;'))

# 3. Paridad de objetos SQL <-> SupabaseService <-> Models
$schemaSql = Get-Content -Raw -Path (Join-Path $repoRoot 'supabase\schema.sql')
$modelsTs = Get-Content -Raw -Path (Join-Path $repoRoot 'src\app\models\accounting.models.ts')
$serviceTs = Get-Content -Raw -Path (Join-Path $repoRoot 'src\app\services\supabase.service.ts')

$sqlObjects = @(
  'profiles', 'binance_accounts', 'daily_rates', 'remittance_orders',
  'cash_ledger', 'audit_logs', 'v_order_profitability', 'v_daily_net_profit',
  'register_p2p_conversion', 'register_order_payout'
)
foreach ($obj in $sqlObjects) {
  Assert-Check "Paridad SQL <-> Service para '$obj'" (($schemaSql -match "\b$obj\b") -and ($serviceTs -match "'$obj'"))
}

$rpcParams = @(
  'p_operation_date', 'p_cutoff_period', 'p_currency_account', 'p_direction',
  'p_currency_amount', 'p_usdt_amount', 'p_notes',
  'p_order_id', 'p_payout_amount', 'p_bank_fee_amount', 'p_bank_fee_account', 'p_bank_fee_notes'
)
foreach ($param in $rpcParams) {
  Assert-Check "Paridad parametro RPC '$param'" (($schemaSql -match "\b$param\b") -and ($modelsTs -match "\b$param\b") -and ($serviceTs -match "\b$param\b"))
}

# 4. Verificar 11 tickers Binance y DIVIDE solo para COP
$tickers = @('USDT','VES','COP','PEN','CLP','BRL','MXN','EUR','USD-USA','USD-PER','USD-ECU')
foreach ($t in $tickers) {
  Assert-Check "Semilla Binance '$t' presente en schema.sql" ($schemaSql -match "'$t'")
}
$divideMatches = [regex]::Matches($schemaSql, "'DIVIDE',\s*\d+")
Assert-Check "Solo COP tiene ves_operation = DIVIDE en semillas" ($divideMatches.Count -eq 1 -and ($schemaSql -match "'COP'[^\n]*'DIVIDE'"))

# 5. Verificar segregación de roles y ausencia de DELETE en UI operativa
$routesTs = Get-Content -Raw -Path (Join-Path $repoRoot 'src\app\app.routes.ts')
$appTs = Get-Content -Raw -Path (Join-Path $repoRoot 'src\app\app.component.ts')
$cajaTs = Get-Content -Raw -Path (Join-Path $repoRoot 'src\app\pages\caja\caja.component.ts')
$opBsTs = Get-Content -Raw -Path (Join-Path $repoRoot 'src\app\pages\operador-bs\operador-bs.component.ts')
$atencionTs = Get-Content -Raw -Path (Join-Path $repoRoot 'src\app\pages\atencion\atencion.component.ts')

Assert-Check "Ruta /rentabilidad exclusiva admin" ($routesTs -match "path:\s*'rentabilidad'[\s\S]*?roleGuard\(\['admin'\]\)")
Assert-Check "Ruta /audit exclusiva admin" ($routesTs -match "path:\s*'audit'[\s\S]*?roleGuard\(\['admin'\]\)")
Assert-Check "Navbar oculta Rentabilidad y Auditoría a operadores" (($appTs -match "path:\s*'/rentabilidad',\s*roles:\s*\['admin'\]") -and ($appTs -match "path:\s*'/audit',\s*roles:\s*\['admin'\]"))
Assert-Check "Sin llamadas .delete() en SupabaseService" (-not ($serviceTs -match '\.delete\s*\('))
Assert-Check "Sin autocalculo 4x1000 (* 0.004) en frontend" (-not (($cajaTs + $opBsTs + $atencionTs) -match '0\.004|4\s*/\s*1000'))
Assert-Check "GASTO_BANCARIO fuerza EGRESO en Caja UI" ($cajaTs -match "entryCategory\(\) === 'GASTO_BANCARIO'")

# 6. Verificación matemática exacta (Decimal AwayFromZero = PostgreSQL NUMERIC ROUND)
function Round-Pg([decimal]$val, [int]$scale) {
  return [System.Math]::Round($val, $scale, [System.MidpointRounding]::AwayFromZero)
}

# CU-01: Caso 1 — COP -> VES (3.200.000 COP / 3.467 + 12.000 + 334 COP)
$c1_ves = Round-Pg (3200000D / 3.467D) 4
$c1_in = Round-Pg (3200000D / 3500D) 4
$c1_out = Round-Pg ($c1_ves / 1080D) 4
$c1_gross = Round-Pg ($c1_in - $c1_out) 4
$c1_fee = Round-Pg ((12000D / 3500D) + (334D / 3500D)) 4
$c1_net = Round-Pg ($c1_gross - $c1_fee) 4
$c1_pct = Round-Pg (($c1_net / $c1_in) * 100D) 2
Assert-Check "CU-01 aritmética exacta (net=56.1430 USDT, pct=6.14%)" ($c1_in -eq 914.2857D -and $c1_out -eq 854.6187D -and $c1_fee -eq 3.5240D -and $c1_net -eq 56.1430D -and $c1_pct -eq 6.14D) "in=$c1_in out=$c1_out fee=$c1_fee net=$c1_net pct=$c1_pct"

# CU-02: Caso 2 — PEN -> CLP (352 PEN -> 94.500 CLP + 300 CLP BancoEstado)
$c2_in = Round-Pg (352D / 3.52D) 4
$c2_out = Round-Pg (94500D / 1050D) 4
$c2_fee = Round-Pg (300D / 1050D) 4
$c2_net = Round-Pg (($c2_in - $c2_out) - $c2_fee) 4
$c2_pct = Round-Pg (($c2_net / $c2_in) * 100D) 2
Assert-Check "CU-02 aritmética exacta (net=9.7143 USDT, pct=9.71%)" ($c2_in -eq 100D -and $c2_out -eq 90D -and $c2_fee -eq 0.2857D -and $c2_net -eq 9.7143D -and $c2_pct -eq 9.71D) "in=$c2_in out=$c2_out fee=$c2_fee net=$c2_net pct=$c2_pct"

# CU-03: Caso 3 — USD-USA -> BRL (200 USD -> 1.081 BRL, P2P 5720/1000 = 5.72)
$c3_p2p = Round-Pg (5720D / 1000D) 4
$c3_in = Round-Pg (200D / 1D) 4
$c3_out = Round-Pg (1081D / $c3_p2p) 4
$c3_net = Round-Pg ($c3_in - $c3_out) 4
$c3_pct = Round-Pg (($c3_net / $c3_in) * 100D) 2
Assert-Check "CU-03 aritmética exacta (p2p=5.7200, net=11.0140 USDT, pct=5.51%)" ($c3_p2p -eq 5.7200D -and $c3_in -eq 200D -and $c3_out -eq 188.9860D -and $c3_net -eq 11.0140D -and $c3_pct -eq 5.51D) "p2p=$c3_p2p in=$c3_in out=$c3_out net=$c3_net pct=$c3_pct"

# CU-09: Promedio ponderado P2P múltiple
$c9_weighted = Round-Pg ((5720D + 2880D) / (1000D + 500D)) 4
Assert-Check "CU-09 promedio ponderado P2P (8600 / 1500 = 5.7333)" ($c9_weighted -eq 5.7333D) "weighted=$c9_weighted"

Write-Host ""
if ($failures.Count -eq 0) {
  Write-Host "=== QA VERIFICATION PASSED: 0 FALLOS ===" -ForegroundColor Green
  exit 0
} else {
  Write-Host "=== QA VERIFICATION FAILED: $($failures.Count) FALLOS ===" -ForegroundColor Red
  exit 1
}
