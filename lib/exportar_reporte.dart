import 'dart:typed_data';

import 'package:excel/excel.dart' as xl;
import 'package:file_saver/file_saver.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

// Exportacion del Reporte de reservas a Excel y PDF, e impresion. El PDF y
// la impresion usan exactamente el mismo documento.

const Map<String, String> _etiquetasEstado = {
  'PENDIENTE': 'Pendiente',
  'APROBADA': 'Aprobada',
  'RECHAZADA': 'Rechazada',
  'CANCELADA': 'Cancelada',
  'ENTREGADA': 'Entregada',
  'DEVUELTA': 'Devuelta',
};

String etiquetaEstadoReserva(String estado) =>
    _etiquetasEstado[estado] ?? estado;

class DatosReporte {
  final List<Map<String, dynamic>> reservas;

  // Filtros aplicados al listado, como pares (nombre, valor).
  final List<(String, String)> filtros;

  final String generadoPor;
  final DateTime generado;

  const DatosReporte({
    required this.reservas,
    required this.filtros,
    required this.generadoPor,
    required this.generado,
  });
}

String _texto(dynamic valor) => (valor ?? '').toString();

// Estado tal como se muestra en el reporte: una solicitud pendiente a la que
// ya le paso la hora de fin sin evaluarse figura como "Pendiente (vencida)".
String _estadoTexto(Map<String, dynamic> reserva) {
  final etiqueta = etiquetaEstadoReserva(_texto(reserva['estado']));

  return reserva['vencida'] == true ? '$etiqueta (vencida)' : etiqueta;
}

String _dos(int valor) => valor.toString().padLeft(2, '0');

// 'AAAA-MM-DD' -> 'DD/MM/AAAA'
String _fecha(String iso) {
  final partes = iso.split('-');

  if (partes.length != 3) return iso;

  return '${partes[2]}/${partes[1]}/${partes[0]}';
}

// Fecha y hora en UTC con "Z" (como llega del backend) -> hora local.
String _fechaHora(dynamic valor) {
  final iso = _texto(valor);

  if (iso.isEmpty) return '';

  final fecha = DateTime.tryParse(iso);

  if (fecha == null) return iso;

  final local = fecha.toLocal();

  return '${_dos(local.day)}/${_dos(local.month)}/${local.year} '
      '${_dos(local.hour)}:${_dos(local.minute)}';
}

String _fechaGeneracion(DateTime fecha) {
  return '${_dos(fecha.day)}/${_dos(fecha.month)}/${fecha.year} '
      '${_dos(fecha.hour)}:${_dos(fecha.minute)}';
}

// La fuente estandar del PDF no tiene algunos signos (guiones largos,
// comillas curvas): se reemplazan por equivalentes simples.
String _limpiar(String texto) {
  return texto
      .replaceAll('—', '-')
      .replaceAll('–', '-')
      .replaceAll('‘', "'")
      .replaceAll('’', "'")
      .replaceAll('“', '"')
      .replaceAll('”', '"')
      .replaceAll('•', '-')
      .replaceAll('…', '...');
}

String _nombreArchivo(String base, DateTime ahora) {
  return '${base}_${ahora.year}${_dos(ahora.month)}${_dos(ahora.day)}_'
      '${_dos(ahora.hour)}${_dos(ahora.minute)}';
}

Map<String, int> _contarPorEstado(List<Map<String, dynamic>> reservas) {
  final conteo = <String, int>{};

  for (final estado in _etiquetasEstado.keys) {
    final cantidad = reservas.where((r) => r['estado'] == estado).length;

    if (cantidad > 0) conteo[estado] = cantidad;
  }

  return conteo;
}

// ---------------------------------------------------------------- Excel

xl.CellStyle _estiloExcel({
  bool encabezado = false,
  bool centrado = false,
}) {
  final linea = xl.Border(
    borderStyle: xl.BorderStyle.Thin,
    borderColorHex: xl.ExcelColor.fromHexString('FFBDBDBD'),
  );

  return xl.CellStyle(
    bold: encabezado,
    fontColorHex: encabezado ? xl.ExcelColor.white : xl.ExcelColor.black,
    backgroundColorHex: encabezado
        ? xl.ExcelColor.fromHexString('FF6750A4')
        : xl.ExcelColor.none,
    horizontalAlign: (encabezado || centrado)
        ? xl.HorizontalAlign.Center
        : xl.HorizontalAlign.Left,
    verticalAlign: encabezado ? xl.VerticalAlign.Center : xl.VerticalAlign.Top,
    textWrapping: xl.TextWrapping.WrapText,
    leftBorder: linea,
    rightBorder: linea,
    topBorder: linea,
    bottomBorder: linea,
  );
}

Future<Uint8List> generarExcel(DatosReporte datos) async {
  final libro = xl.Excel.createExcel();

  final hojaInicial = libro.getDefaultSheet() ?? 'Sheet1';
  libro.rename(hojaInicial, 'Reservas');

  final hoja = libro['Reservas'];

  const encabezados = [
    'N°',
    'Código inventario',
    'Recurso',
    'Ubicación',
    'Solicitante',
    'Email',
    'Fecha',
    'Hora inicio',
    'Hora fin',
    'Estado',
    'Entrega (fecha y hora)',
    'Devolución (fecha y hora)',
    'Motivo',
  ];

  // Columnas que van centradas (numero, fechas, horas y estado).
  const centradas = {0, 6, 7, 8, 9, 10, 11};

  hoja.appendRow([for (final e in encabezados) xl.TextCellValue(e)]);

  for (var c = 0; c < encabezados.length; c++) {
    hoja.cell(xl.CellIndex.indexByColumnRow(columnIndex: c, rowIndex: 0))
        .cellStyle = _estiloExcel(encabezado: true);
  }

  for (var i = 0; i < datos.reservas.length; i++) {
    final r = datos.reservas[i];

    hoja.appendRow([
      xl.IntCellValue((r['id'] as num).toInt()),
      xl.TextCellValue(_texto(r['recurso_codigo_inventario'])),
      xl.TextCellValue(_texto(r['recurso_nombre'])),
      xl.TextCellValue(_texto(r['recurso_ubicacion'])),
      xl.TextCellValue(_texto(r['solicitante_nombre'])),
      xl.TextCellValue(_texto(r['solicitante_email'])),
      xl.TextCellValue(_fecha(_texto(r['fecha']))),
      xl.TextCellValue(_texto(r['hora_inicio'])),
      xl.TextCellValue(_texto(r['hora_fin'])),
      xl.TextCellValue(_estadoTexto(r)),
      xl.TextCellValue(_fechaHora(r['fecha_entrega'])),
      xl.TextCellValue(_fechaHora(r['fecha_devolucion'])),
      xl.TextCellValue(_texto(r['motivo'])),
    ]);

    for (var c = 0; c < encabezados.length; c++) {
      hoja.cell(
        xl.CellIndex.indexByColumnRow(columnIndex: c, rowIndex: i + 1),
      ).cellStyle = _estiloExcel(centrado: centradas.contains(c));
    }
  }

  const anchos = [
    6.0, 18.0, 28.0, 24.0, 28.0, 32.0, 12.0, 12.0, 10.0, 18.0, 22.0, 24.0,
    45.0,
  ];

  for (var c = 0; c < anchos.length; c++) {
    hoja.setColumnWidth(c, anchos[c]);
  }

  // Segunda hoja: datos del reporte y totales por estado.
  final resumen = libro['Resumen'];
  final negrita = xl.CellStyle(bold: true);

  void fila(List<xl.CellValue> celdas, {bool destacada = false}) {
    resumen.appendRow(celdas);

    if (destacada) {
      resumen
          .cell(
            xl.CellIndex.indexByColumnRow(
              columnIndex: 0,
              rowIndex: resumen.maxRows - 1,
            ),
          )
          .cellStyle = negrita;
    }
  }

  fila([xl.TextCellValue('Reporte de reservas - ReservaLab')],
      destacada: true);
  fila([
    xl.TextCellValue('Generado'),
    xl.TextCellValue(_fechaGeneracion(datos.generado)),
  ]);
  fila([
    xl.TextCellValue('Generado por'),
    xl.TextCellValue(datos.generadoPor),
  ]);
  fila([xl.TextCellValue('')]);
  fila([xl.TextCellValue('Filtros aplicados')], destacada: true);

  for (final (nombre, valor) in datos.filtros) {
    fila([xl.TextCellValue(nombre), xl.TextCellValue(valor)]);
  }

  fila([xl.TextCellValue('')]);
  fila([xl.TextCellValue('Reservas por estado')], destacada: true);

  _contarPorEstado(datos.reservas).forEach((estado, cantidad) {
    fila([
      xl.TextCellValue(etiquetaEstadoReserva(estado)),
      xl.IntCellValue(cantidad),
    ]);
  });

  fila([
    xl.TextCellValue('Total'),
    xl.IntCellValue(datos.reservas.length),
  ], destacada: true);

  resumen.setColumnWidth(0, 30.0);
  resumen.setColumnWidth(1, 30.0);

  libro.setDefaultSheet('Reservas');

  // encode() solo devuelve los bytes. (save() en la web descarga el archivo
  // por su cuenta, y eso generaba una segunda descarga.)
  final dynamic resultado = libro.encode();
  final dynamic bytes = resultado is Future ? await resultado : resultado;

  if (bytes == null) {
    throw Exception('No se pudo generar el archivo de Excel');
  }

  return Uint8List.fromList((bytes as List).cast<int>());
}

Future<void> guardarReporteExcel(DatosReporte datos) async {
  await FileSaver.instance.saveFile(
    name: _nombreArchivo('reporte_reservas', datos.generado),
    bytes: await generarExcel(datos),
    fileExtension: 'xlsx',
    mimeType: MimeType.microsoftExcel,
  );
}

// ------------------------------------------------------------------ PDF

final PdfColor _morado = PdfColor.fromInt(0xFF6750A4);
final PdfColor _moradoClaro = PdfColor.fromInt(0xFFEADDFF);

// En hoja vertical no entran diez columnas: se juntan datos relacionados en
// la misma celda (recurso y ubicacion, fecha y horario, entrega y
// devolucion) y la letra baja un poco.
Future<Uint8List> generarPdf(
  DatosReporte datos, {
  bool vertical = false,
}) async {
  final documento = pw.Document(
    title: 'Reporte de reservas',
    author: 'ReservaLab',
  );

  final double tamanoLetra = vertical ? 7.5 : 8;

  pw.Widget celda(String texto, {bool encabezado = false}) {
    return pw.Padding(
      padding: pw.EdgeInsets.symmetric(
        horizontal: vertical ? 3 : 4,
        vertical: 4,
      ),
      child: pw.Text(
        _limpiar(texto),
        style: pw.TextStyle(
          fontSize: encabezado ? tamanoLetra + 0.5 : tamanoLetra,
          fontWeight: encabezado ? pw.FontWeight.bold : pw.FontWeight.normal,
          color: encabezado ? PdfColors.white : PdfColors.black,
        ),
      ),
    );
  }

  final List<String> titulos = vertical
      ? const [
          'N°',
          'Recurso / ubicación',
          'Solicitante',
          'Fecha / horario',
          'Estado',
          'Entrega / devolución',
          'Motivo',
        ]
      : const [
          'N°',
          'Recurso',
          'Ubicación',
          'Solicitante',
          'Fecha',
          'Horario',
          'Estado',
          'Entrega',
          'Devolución',
          'Motivo',
        ];

  final Map<int, pw.TableColumnWidth> anchos = vertical
      ? const {
          0: pw.FlexColumnWidth(0.5),
          1: pw.FlexColumnWidth(2.2),
          2: pw.FlexColumnWidth(1.7),
          3: pw.FlexColumnWidth(1.5),
          4: pw.FlexColumnWidth(1.2),
          5: pw.FlexColumnWidth(1.8),
          6: pw.FlexColumnWidth(2.0),
        }
      : const {
          0: pw.FlexColumnWidth(0.6),
          1: pw.FlexColumnWidth(2.2),
          2: pw.FlexColumnWidth(1.6),
          3: pw.FlexColumnWidth(2),
          4: pw.FlexColumnWidth(1.2),
          5: pw.FlexColumnWidth(1.3),
          6: pw.FlexColumnWidth(1.2),
          7: pw.FlexColumnWidth(1.6),
          8: pw.FlexColumnWidth(1.6),
          9: pw.FlexColumnWidth(2.4),
        };

  final filas = <pw.TableRow>[
    pw.TableRow(
      repeat: true,
      decoration: pw.BoxDecoration(color: _morado),
      children: [for (final t in titulos) celda(t, encabezado: true)],
    ),
  ];

  for (var i = 0; i < datos.reservas.length; i++) {
    final r = datos.reservas[i];

    final recurso =
        '[${_texto(r['recurso_codigo_inventario'])}] ${_texto(r['recurso_nombre'])}';
    final fecha = _fecha(_texto(r['fecha']));
    final horario = '${_texto(r['hora_inicio'])} - ${_texto(r['hora_fin'])}';
    final entrega = _fechaHora(r['fecha_entrega']);
    final devolucion = _fechaHora(r['fecha_devolucion']);

    final List<pw.Widget> celdas;

    if (vertical) {
      final movimientos = [
        if (entrega.isNotEmpty) 'Ent. $entrega',
        if (devolucion.isNotEmpty) 'Dev. $devolucion',
      ];

      celdas = [
        celda(_texto(r['id'])),
        celda('$recurso\n${_texto(r['recurso_ubicacion'])}'),
        celda(_texto(r['solicitante_nombre'])),
        celda('$fecha\n$horario'),
        celda(_estadoTexto(r)),
        celda(movimientos.isEmpty ? '-' : movimientos.join('\n')),
        celda(_texto(r['motivo'])),
      ];
    } else {
      celdas = [
        celda(_texto(r['id'])),
        celda(recurso),
        celda(_texto(r['recurso_ubicacion'])),
        celda(_texto(r['solicitante_nombre'])),
        celda(fecha),
        celda(horario),
        celda(_estadoTexto(r)),
        celda(entrega),
        celda(devolucion),
        celda(_texto(r['motivo'])),
      ];
    }

    filas.add(
      pw.TableRow(
        decoration: pw.BoxDecoration(
          color: i.isOdd ? PdfColors.grey100 : PdfColors.white,
        ),
        children: celdas,
      ),
    );
  }

  final conteo = _contarPorEstado(datos.reservas);
  final filtrosTexto = datos.filtros
      .map((f) => '${f.$1}: ${_limpiar(f.$2)}')
      .join('   |   ');
  final totalesTexto = 'Total: ${datos.reservas.length}'
      '${conteo.entries.map((e) => '   |   ${etiquetaEstadoReserva(e.key)}: ${e.value}').join()}';

  documento.addPage(
    pw.MultiPage(
      pageFormat: vertical ? PdfPageFormat.a4 : PdfPageFormat.a4.landscape,
      margin: pw.EdgeInsets.all(vertical ? 24 : 28),
      maxPages: 2000,
      footer: (contexto) => pw.Container(
        alignment: pw.Alignment.centerRight,
        margin: const pw.EdgeInsets.only(top: 8),
        child: pw.Text(
          'ReservaLab - Página ${contexto.pageNumber} de '
          '${contexto.pagesCount}',
          style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
        ),
      ),
      build: (contexto) => [
        pw.Text(
          'Reporte de reservas',
          style: pw.TextStyle(
            fontSize: vertical ? 18 : 20,
            fontWeight: pw.FontWeight.bold,
            color: _morado,
          ),
        ),
        pw.SizedBox(height: 2),
        pw.Text(
          'ReservaLab - Gestión de reservas de laboratorios y recursos '
          'académicos',
          style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700),
        ),
        pw.SizedBox(height: 10),
        pw.Container(
          width: double.infinity,
          padding: const pw.EdgeInsets.all(8),
          decoration: pw.BoxDecoration(
            color: _moradoClaro,
            borderRadius: pw.BorderRadius.circular(4),
          ),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(
                'Generado el ${_fechaGeneracion(datos.generado)} por '
                '${_limpiar(datos.generadoPor)}',
                style: const pw.TextStyle(fontSize: 9),
              ),
              pw.SizedBox(height: 3),
              pw.Text(
                'Filtros: $filtrosTexto',
                style: const pw.TextStyle(fontSize: 9),
              ),
              pw.SizedBox(height: 3),
              pw.Text(
                totalesTexto,
                style: pw.TextStyle(
                  fontSize: 9,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
            ],
          ),
        ),
        pw.SizedBox(height: 12),
        pw.Table(
          border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
          defaultVerticalAlignment: pw.TableCellVerticalAlignment.middle,
          columnWidths: anchos,
          children: filas,
        ),
      ],
    ),
  );

  return documento.save();
}

Future<void> guardarReportePdf(
  DatosReporte datos, {
  bool vertical = false,
}) async {
  await FileSaver.instance.saveFile(
    name: _nombreArchivo('reporte_reservas', datos.generado),
    bytes: await generarPdf(datos, vertical: vertical),
    fileExtension: 'pdf',
    mimeType: MimeType.pdf,
  );
}

// Abre el dialogo de impresion del sistema con el mismo PDF.
Future<void> imprimirReporte(
  DatosReporte datos, {
  bool vertical = false,
}) async {
  final bytes = await generarPdf(datos, vertical: vertical);

  await Printing.layoutPdf(
    name: _nombreArchivo('reporte_reservas', datos.generado),
    format: vertical ? PdfPageFormat.a4 : PdfPageFormat.a4.landscape,
    onLayout: (formato) async => bytes,
  );
}
