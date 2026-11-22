import 'dart:typed_data';

import 'package:excel/excel.dart' as xl;
import 'package:file_saver/file_saver.dart';
import 'package:flutter/services.dart' show rootBundle;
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

// Membrete institucional que va al comienzo de los PDF, la impresion y el
// Excel (observacion del profesor: "ponerle un membrete a los archivos
// exportables").
const String _membreteUniversidad = 'UNIVERSIDAD NACIONAL DE CONCEPCIÓN';
const String _membreteFacultad =
    'FACULTAD DE CIENCIAS ECONÓMICAS Y ADMINISTRATIVAS';
const String _membreteDireccion =
    'Ruta PY-05 «Gral. Bernardino Caballero» Km 210 - Concepción, Paraguay';
const String _membreteContacto = 'Tel.: 0981 860 090  |  fcea-unc.edu.py';

// Los logos se leen una sola vez desde los assets.
pw.MemoryImage? _logoUnc;
pw.MemoryImage? _logoFcea;

Future<pw.MemoryImage?> _cargarLogo(String ruta) async {
  try {
    final datos = await rootBundle.load(ruta);

    return pw.MemoryImage(datos.buffer.asUint8List());
  } catch (_) {
    // Si el logo no se pudo leer, el membrete se arma igual, sin imagen.
    return null;
  }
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

  // Membrete institucional (filas de texto arriba de la tabla).
  final estiloTitulo = xl.CellStyle(bold: true, fontSize: 14);
  final estiloSubtitulo = xl.CellStyle(bold: true, fontSize: 11);

  hoja.appendRow([xl.TextCellValue(_membreteUniversidad)]);
  hoja.appendRow([xl.TextCellValue(_membreteFacultad)]);
  hoja.appendRow([xl.TextCellValue(_membreteDireccion)]);
  hoja.appendRow([xl.TextCellValue(_membreteContacto)]);
  hoja.appendRow([xl.TextCellValue('')]);
  hoja.appendRow([xl.TextCellValue('Reporte de reservas - ReservaLab')]);
  hoja.appendRow([
    xl.TextCellValue(
      'Generado el ${_fechaGeneracion(datos.generado)} por '
      '${datos.generadoPor}',
    ),
  ]);
  hoja.appendRow([xl.TextCellValue('')]);

  hoja.cell(xl.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 0))
      .cellStyle = estiloTitulo;
  hoja.cell(xl.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 1))
      .cellStyle = estiloSubtitulo;
  hoja.cell(xl.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 5))
      .cellStyle = estiloSubtitulo;

  // La tabla empieza despues del membrete.
  final filaTitulos = hoja.maxRows;

  hoja.appendRow([for (final e in encabezados) xl.TextCellValue(e)]);

  for (var c = 0; c < encabezados.length; c++) {
    hoja.cell(
      xl.CellIndex.indexByColumnRow(columnIndex: c, rowIndex: filaTitulos),
    ).cellStyle = _estiloExcel(encabezado: true);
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
        xl.CellIndex.indexByColumnRow(
          columnIndex: c,
          rowIndex: filaTitulos + 1 + i,
        ),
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
//
// "formato" es el tamano de papel elegido (en la impresion puede cambiar
// desde el dialogo del sistema): el contenido se reparte segun ese tamano y
// su orientacion.
Future<Uint8List> generarPdf(
  DatosReporte datos, {
  bool vertical = false,
  PdfPageFormat? formato,
}) async {
  final PdfPageFormat pagina = formato ??
      (vertical ? PdfPageFormat.a4 : PdfPageFormat.a4.landscape);

  vertical = pagina.height > pagina.width;

  _logoUnc ??= await _cargarLogo('assets/logo_unc.png');
  _logoFcea ??= await _cargarLogo('assets/logo_fcea.png');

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
      pageFormat: pagina,
      // Margen inferior mayor: asi el pie con el numero de pagina queda
      // dentro del area imprimible tambien en hoja vertical.
      margin: pw.EdgeInsets.fromLTRB(28, 28, 28, vertical ? 46 : 40),
      maxPages: 2000,
      footer: (contexto) => pw.Container(
        width: double.infinity,
        margin: const pw.EdgeInsets.only(top: 10),
        padding: const pw.EdgeInsets.only(top: 4),
        decoration: const pw.BoxDecoration(
          border: pw.Border(
            top: pw.BorderSide(color: PdfColors.grey400, width: 0.5),
          ),
        ),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text(
              'ReservaLab',
              style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
            ),
            pw.Text(
              'Página ${contexto.pageNumber} de ${contexto.pagesCount}',
              style: pw.TextStyle(
                fontSize: 9,
                fontWeight: pw.FontWeight.bold,
                color: PdfColors.grey800,
              ),
            ),
          ],
        ),
      ),
      build: (contexto) => [
        // Membrete institucional.
        pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.center,
          children: [
            _logoUnc != null
                ? pw.Image(_logoUnc!, width: 56, height: 56)
                : pw.SizedBox(width: 56, height: 56),
            pw.SizedBox(width: 12),
            pw.Expanded(
              child: pw.Column(
                children: [
                  pw.Text(
                    _limpiar(_membreteUniversidad),
                    textAlign: pw.TextAlign.center,
                    style: pw.TextStyle(
                      fontSize: vertical ? 12 : 14,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                  pw.SizedBox(height: 2),
                  pw.Text(
                    _limpiar(_membreteFacultad),
                    textAlign: pw.TextAlign.center,
                    style: pw.TextStyle(
                      fontSize: vertical ? 9.5 : 11,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                  pw.SizedBox(height: 3),
                  pw.Text(
                    _limpiar(_membreteDireccion),
                    textAlign: pw.TextAlign.center,
                    style: const pw.TextStyle(fontSize: 8),
                  ),
                  pw.Text(
                    _limpiar(_membreteContacto),
                    textAlign: pw.TextAlign.center,
                    style: const pw.TextStyle(fontSize: 8),
                  ),
                ],
              ),
            ),
            pw.SizedBox(width: 12),
            _logoFcea != null
                ? pw.Image(_logoFcea!, width: 56, height: 56)
                : pw.SizedBox(width: 56, height: 56),
          ],
        ),
        pw.SizedBox(height: 6),
        pw.Divider(color: _morado, thickness: 1.5),
        pw.SizedBox(height: 8),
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

// Tamanos de hoja que se pueden elegir para el PDF y la impresion.
const List<String> tamanosHoja = ['A4', 'A3', 'Oficio', 'Carta'];

// Oficio (Paraguay): 216 x 330 mm.
PdfPageFormat formatoHoja(String tamano, {bool vertical = false}) {
  final PdfPageFormat base = switch (tamano) {
    'A3' => PdfPageFormat.a3,
    'Carta' => PdfPageFormat.letter,
    'Oficio' => const PdfPageFormat(
        216 * PdfPageFormat.mm,
        330 * PdfPageFormat.mm,
      ),
    _ => PdfPageFormat.a4,
  };

  return vertical ? base : base.landscape;
}

Future<void> guardarReportePdf(
  DatosReporte datos, {
  bool vertical = false,
  String tamano = 'A4',
}) async {
  await FileSaver.instance.saveFile(
    name: _nombreArchivo('reporte_reservas', datos.generado),
    bytes: await generarPdf(
      datos,
      vertical: vertical,
      formato: formatoHoja(tamano, vertical: vertical),
    ),
    fileExtension: 'pdf',
    mimeType: MimeType.pdf,
  );
}

// Abre el dialogo de impresion del sistema con el mismo PDF.
Future<void> imprimirReporte(
  DatosReporte datos, {
  bool vertical = false,
  String tamano = 'A4',
}) async {
  await Printing.layoutPdf(
    name: _nombreArchivo('reporte_reservas', datos.generado),
    format: formatoHoja(tamano, vertical: vertical),
    // El documento se arma con el tamano de hoja elegido en el reporte (el
    // pie de pagina queda al final de esa hoja). Si el sistema pide otro
    // formato, se vuelve a armar para ese tamano.
    onLayout: (formato) => generarPdf(
      datos,
      vertical: vertical,
      formato: formato,
    ),
  );
}
