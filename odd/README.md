# Registro ODD y Casos de Uso QA — TasasCambiosDorado

Este directorio almacena la trazabilidad completa de **Organic-Driven Development (ODD)** y las pruebas basadas en **Casos de Uso de QA** para cada característica de **TasasCambiosDorado**, gobernadas por [AGENTS.md](../AGENTS.md).

## Estructura por Característica

Por cada funcionalidad creada o modificada, el Orquestador genera una subcarpeta en `odd/features/<feature-slug>/` con tres documentos obligatorios:

1. `01-backend-odd.md` *(creado por `backend-odd` usando [01-backend-odd.template.md](./templates/01-backend-odd.template.md))*
   - Documenta las **7 etapas ODD** del Backend (Supabase / PostgreSQL) y el detalle + resultados de sus **Unit Tests (AAA)**.
2. `02-frontend-odd.md` *(creado por `frontend-odd` usando [02-frontend-odd.template.md](./templates/02-frontend-odd.template.md))*
   - Documenta las **7 etapas ODD** del Frontend (Angular 19 Standalone + Signals + Tailwind CSS) manteniendo paridad arquitectónica y de contratos con el Backend.
3. `03-qa-use-cases.md` *(creado por `qa-functional` usando [03-qa-use-cases.template.md](./templates/03-qa-use-cases.template.md))*
   - Audita ambos documentos ODD, deriva los **Casos de Uso (`CU-XXX`)** de la característica, ejecuta la validación funcional y emite el dictamen `APPROVED` o `REJECTED`.

## Regla de Oro

Ninguna característica pasa a producción si cualquiera de las 7 etapas ODD carece de documentación, si faltan los Unit Tests del Backend o si algún Caso de Uso de QA no está en estado `PASS`.
