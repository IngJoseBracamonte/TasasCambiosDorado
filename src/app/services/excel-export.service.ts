import { Injectable } from '@angular/core';
import * as XLSX from 'xlsx';

export interface ExcelSheetData {
  sheetName: string;
  rows: Record<string, unknown>[];
}

@Injectable({
  providedIn: 'root',
})
export class ExcelExportService {
  /**
   * Genera y descarga un archivo Excel (.xlsx) con una o más hojas.
   */
  exportToExcel(fileName: string, sheets: ExcelSheetData[]): void {
    const workbook = XLSX.utils.book_new();

    for (const sheet of sheets) {
      const safeSheetName = (sheet.sheetName || 'Hoja').slice(0, 31);
      const worksheet = XLSX.utils.json_to_sheet(sheet.rows);
      XLSX.utils.book_append_sheet(workbook, worksheet, safeSheetName);
    }

    const normalizedFileName = fileName.endsWith('.xlsx') ? fileName : `${fileName}.xlsx`;
    XLSX.writeFile(workbook, normalizedFileName);
  }
}
