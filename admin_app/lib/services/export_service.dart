import 'dart:io';

import 'package:excel/excel.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

/// Generates CSV / PDF / Excel files from real database rows and returns
/// the saved file so the UI can share it (share sheet / download).
class ExportService {
  static Future<File> _tmp(String name) async {
    final dir = await getTemporaryDirectory();
    return File('${dir.path}/$name');
  }

  static String _csvEscape(String v) {
    if (v.contains('"') || v.contains(',') || v.contains('\n')) {
      return '"${v.replaceAll('"', '""')}"';
    }
    return v;
  }

  static Future<File> toCsv(
      String fileName, List<String> headers, List<List<String>> rows) async {
    final buffer = StringBuffer();
    buffer.writeln(headers.map(_csvEscape).join(','));
    for (final r in rows) {
      buffer.writeln(r.map(_csvEscape).join(','));
    }
    final file = await _tmp(fileName);
    await file.writeAsString(buffer.toString(), flush: true);
    return file;
  }

  static Future<File> toPdf(String title, List<String> headers,
      List<List<String>> rows) async {
    final doc = pw.Document();
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.all(24),
        header: (ctx) => pw.Text(title,
            style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold)),
        build: (ctx) => [
          pw.TableHelper.fromTextArray(
            headers: headers,
            data: rows,
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold),
            cellStyle: const pw.TextStyle(fontSize: 8),
            headerCellStyle: const pw.TextStyle(fontSize: 8),
          ),
        ],
      ),
    );
    final file = await _tmp('report.pdf');
    await file.writeAsBytes(await doc.save(), flush: true);
    return file;
  }

  static Future<File> toExcel(String sheetName, List<String> headers,
      List<List<String>> rows) async {
    final excel = Excel.createExcel();
    final sheet = excel[sheetName];
    sheet.appendRow(headers.map((h) => TextCellValue(h)).toList());
    for (final r in rows) {
      sheet.appendRow(r.map((c) => TextCellValue(c)).toList());
    }
    final encoded = await excel.encode();
    if (encoded == null) throw Exception('Excel generation failed.');
    final file = await _tmp('report.xlsx');
    await file.writeAsBytes(encoded, flush: true);
    return file;
  }
}
