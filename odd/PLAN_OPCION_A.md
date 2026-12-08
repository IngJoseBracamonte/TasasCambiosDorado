# Plan Contable y Hoja de Ruta Oficial — Opción A (`Caja` Binance + Tasa de Costo del Día)

Este documento fija el diseño contable y funcional aprobado (**Opción A**) que deben seguir el **Agente Orquestador** ([AGENTS.md](../AGENTS.md)) y los tres roles especializados (`backend-odd`, `frontend-odd`, `qa-functional`).

## 1. Reglas de Negocio Invariantes (Opción A)

1. **Tickers Oficiales de Binance:**
   - Moneda funcional pivote de cálculo: `USDT`.
   - Cajas operativas base: `USDT`, `VES`, `COP`, `PEN`, `CLP`, `BRL`, `MXN`, `EUR`, `USD-USA` (Zelle/USA), `USD-PER` (Dólares en Perú), `USD-ECU` (Dólares en Ecuador).
   - Regla matemática por activo hacia `VES`: `DIVIDE` para `COP` (ej. `COP / 3.467 = VES`); `MULTIPLY` para el resto (`Monto * Tasa = VES`).
2. **Libro de `Caja` (`cash_ledger`) estilo AppSheet (Sin autocalcular impuestos/comisiones):**
   - Todo movimiento es un `INGRESO` o `EGRESO` con `operation_date` (fecha del movimiento), `cutoff_period` (fecha de corte/período contable, ej. `2026-12-01`), `account_code` (moneda Binance), `category` y `amount`.
   - **Prohibido autocalcular porcentajes bancarios:** Salidas como el `4x1000` en Colombia (`12.000,00 COP`) o los `300 CLP` de transferencia interbancaria desde **BancoEstado** en Chile se ingresan por su **monto exacto** como `EGRESO` con categoría `GASTO_BANCARIO` (suelto en la `Caja` del día o opcionalmente vinculado a una orden/pago).
3. **Costo Real en `USDT` del Día (`Opción A`):**
   - Para cada caja y fecha, PostgreSQL determina la tasa `Moneda / USDT` usando:
     1. El promedio ponderado real de las conversiones `Moneda ↔ USDT` registradas por `operador_control` en esa fecha; o
     2. Si no hubo conversión P2P ese día en esa moneda, la tasa base vigente en `daily_rates` / `binance_accounts.default_usdt_rate`.
4. **Roles y Segregación RLS:**
   - `atencion_cliente`: Registra la orden con lo que arrojó el bot de Telegram (`RATE`, `FIXED_FEE` o `PERCENTAGE`), cuánto entró en origen y cuánto solicitó enviar en destino (generando el `INGRESO` en `Caja`). No ve utilidades.
   - `operador_bs`: Ve cola de órdenes hacia `VES` y registra `1` o `N` transferencias/Pagos Móviles por orden (generando `EGRESO` en `Caja VES`). No ve utilidades.
   - `operador_control`: Opera la `Caja`, registra conversiones `Moneda ↔ USDT`, pagos directos `Moneda A → Moneda B` y `Egresos` bancarios explícitos (`4x1000`, `300 CLP`, ajustes), además de actualizar tasas base del día. No ve el estado de resultados consolidado si no es `admin`.
   - `admin`: Acceso total a la ingeniería inversa por orden (`USDT_entrada - USDT_salida`), a la utilidad neta consolidada (`Ganancia Bruta Órdenes - Egresos Bancarios en USDT`) y a `audit_logs`.

## 2. Paquetes de Trabajo ODD (`odd/features/`)

1. **`odd/features/01-core-contable-opcion-a/`**: Esquema PostgreSQL completo, vistas/funciones de cálculo inverso, triggers `Orden <-> Caja`, políticas RLS, `audit_logs` y suite de **Unit Tests SQL (AAA)** con los 3 casos contables verificados (`COP 4x1000`, `CLP 300 BancoEstado` con comisión fija, y `USD-USA -> BRL` por porcentaje).
2. **`odd/features/02-bandejas-atencion-y-bs/`**: Contratos TypeScript, `SupabaseService`, `roleGuard`, formulario ágil de `Atención al Cliente` y bandeja `1:N` de `Operador Bs`.
3. **`odd/features/03-caja-control-y-rentabilidad/`**: Vista `Caja` agrupada por fecha y corte (estilo AppSheet) para `Operador Control`, carga de conversiones `USDT` / egresos bancarios explícitos y Dashboard Contable de Ingeniería Inversa para `Admin` + validación integral de Casos de Uso por `qa-functional`.
