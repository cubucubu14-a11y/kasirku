import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_bluetooth_serial/flutter_bluetooth_serial.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/api_service.dart';
import '../services/database_helper.dart';
import '../services/printer_service.dart';
import '../services/sync_service.dart';

class RiwayatScreen extends StatefulWidget {
  const RiwayatScreen({super.key});
  @override
  State<RiwayatScreen> createState() => _RiwayatScreenState();
}

class _RiwayatScreenState extends State<RiwayatScreen> {
  List<Map<String, dynamic>> _riwayat = [];
  List<String> _zombieIds = [];
  
  String _filterAktif = 'Hari Ini';
  DateTime _selectedDate = DateTime.now();
  DateTime? _customStartDate;
  DateTime? _customEndDate;
  
  String _namaCabang = '';
  String _namaKasir = '';

  bool _sedangSinkron = false;
  bool _isOwner = false;
  
  final NumberFormat _currencyFormat = NumberFormat.currency(locale: 'id_ID', symbol: 'Rp ', decimalDigits: 0);

  @override
  void initState() {
    super.initState();
    _checkOwner();
    _loadDataPengaturan();
    _loadRiwayat();
  }

  Future<void> _checkOwner() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _isOwner = prefs.getBool('is_owner') ?? false;
    });
  }

  Future<void> _loadDataPengaturan() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _namaCabang = prefs.getString('nama_cabang') ?? '';
      _namaKasir = prefs.getString('nama_kasir') ?? '';
    });
  }

  Future<void> _loadRiwayat() async {
    String? startFilter;
    String? endFilter;
    final formatter = DateFormat('yyyy-MM-dd');

    if (!_isOwner) {
      _filterAktif = 'Hari Ini';
      startFilter = formatter.format(DateTime.now());
      endFilter = startFilter;
    } else {
      if (_filterAktif == 'Hari Ini') {
        startFilter = formatter.format(_selectedDate);
        endFilter = startFilter;
      } else if (_filterAktif == 'Bulan Ini') {
        final now = DateTime.now();
        startFilter = formatter.format(DateTime(now.year, now.month, 1));
        endFilter = formatter.format(DateTime(now.year, now.month + 1, 0));
      } else if (_filterAktif == 'Custom') {
        if (_customStartDate != null && _customEndDate != null) {
          startFilter = formatter.format(_customStartDate!);
          endFilter = formatter.format(_customEndDate!);
        }
      }
    }

    final data = await DatabaseHelper.instance.getTransaksiRange(
      startDate: startFilter,
      endDate: endFilter,
    );

    if (!mounted) return;
    setState(() {
      _riwayat = data;
      _zombieIds = [];
    });

    if (_isOwner && startFilter != null && endFilter != null && startFilter == endFilter) {
       final zombies = await SyncService.instance.cekDataZombie(filterTanggal: startFilter);
       if (mounted) setState(() => _zombieIds = zombies);
    }
  }

  void _geserTanggal(int days) {
    if (!_isOwner) return;
    setState(() {
      _filterAktif = 'Hari Ini';
      _selectedDate = _selectedDate.add(Duration(days: days));
    });
    _loadRiwayat();
  }

  int get _totalHariAktif {
    if (_transaksiAktif.isEmpty) return 0;
    final uniqueDates = _transaksiAktif.map((t) => t['tanggal'].toString()).toSet();
    return uniqueDates.length;
  }

  String get _labelHari {
    if (_totalHariAktif == 0) return 'Data 0 Hari';
    if (_filterAktif == 'Hari Ini') return 'Data Hari Ini';
    return 'Data $_totalHariAktif Hari'; 
  }

  List<Map<String, dynamic>> get _transaksiAktif => _riwayat.where((t) => (t['status_sync'] as num).toInt() != 2).toList();
  int get _totalTransaksi => _transaksiAktif.length;
  int get _totalOmset => _transaksiAktif.fold<int>(0, (sum, t) => sum + (t['total'] as num).toInt());
  int get _totalTunai => _transaksiAktif.where((t) => (t['metode']?.toString().toLowerCase() ?? 'tunai') == 'tunai').fold<int>(0, (sum, t) => sum + (t['total'] as num).toInt());
  int get _totalQris => _transaksiAktif.where((t) { final method = t['metode']?.toString().toLowerCase() ?? ''; return method == 'qris' || method == 'kris'; }).fold<int>(0, (sum, t) => sum + (t['total'] as num).toInt());

  List<MapEntry<String, Map<String, int>>> get _peringkatProduk {
    final sales = <String, Map<String, int>>{};
    for (final trx in _transaksiAktif) {
      try {
        final items = jsonDecode(trx['items_json']) as List<dynamic>;
        for (final raw in items) {
          final item = Map<String, dynamic>.from(raw as Map);
          final name = item['nama'].toString();
          final qty = (item['qty'] as num).toInt();
          final price = (item['harga'] as num).toInt();
          final totals = sales.putIfAbsent(name, () => {'qty': 0, 'nominal': 0});
          totals['qty'] = totals['qty']! + qty;
          totals['nominal'] = totals['nominal']! + price * qty;
        }
      } catch (_) {}
    }
    final result = sales.entries.toList()..sort((a, b) {
      final byQty = b.value['qty']!.compareTo(a.value['qty']!);
      return byQty != 0 ? byQty : b.value['nominal']!.compareTo(a.value['nominal']!);
    });
    return result;
  }

  void _snack(String message) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _sinkronSemua() async {
    if (_sedangSinkron) return;
    final prefs = await SharedPreferences.getInstance();
    final url = prefs.getString('url_appscript') ?? '';
    if (url.isEmpty) { _snack('URL Apps Script belum diisi di menu Pengaturan'); return; }

    setState(() => _sedangSinkron = true);
    Map<String, int> result = {'success': 0, 'failed': 0};
    String lastError = '';
    try {
      result = await SyncService.instance.syncPending();
    } catch (e) {
      lastError = e.toString();
    } finally {
      if (mounted) setState(() => _sedangSinkron = false);
    }
    await _loadRiwayat();
    
    if (result['failed'] == 0) {
      _snack('Berhasil sinkron ${result['success']} transaksi');
    } else {
      _snack('Gagal: ${ApiService.lastError}');
    }
  }

  Future<void> _paksaHijau() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Paksa Sinkron (Hijau)?'),
        content: const Text('Fitur ini akan mengubah status semua transaksi Oranye menjadi Hijau. Gunakan HANYA jika kamu yakin data transaksi tersebut sudah masuk ke Google Sheets.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Paksa Hijau')),
        ],
      ),
    ) ?? false;
    if (!confirm) return;

    final db = await DatabaseHelper.instance.database;
    await db.update('transaksi', {'status_sync': 1}, where: 'status_sync = ?', whereArgs: [0]);
    await db.delete('sync_queue');
    
    await _loadRiwayat();
    _snack('Status transaksi berhasil dipaksa menjadi Hijau');
  }

  Future<void> _hapusZombie(String id) async {
    final confirm = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Hapus Data Zombie?'),
      content: Text('Hapus transaksi $id dari Google Sheets secara permanen?'),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')), ElevatedButton(style: ElevatedButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(ctx, true), child: const Text('Hapus'))],
    )) ?? false;
    if (!confirm) return;

    final prefs = await SharedPreferences.getInstance();
    final url = prefs.getString('url_appscript') ?? '';
    final branch = prefs.getString('nama_cabang') ?? '';
    final ok = await ApiService.hapusTransaksi(url: url, namaCabang: branch, idTransaksi: id);
    if (ok) { _snack('Data zombie dihapus dari Sheet'); _loadRiwayat(); } 
    else { _snack('Gagal menghapus: ${ApiService.lastError}'); }
  }

  Future<void> _tarikZombie(String id) async {
    final prefs = await SharedPreferences.getInstance();
    final url = prefs.getString('url_appscript') ?? '';
    final branch = prefs.getString('nama_cabang') ?? '';
    final data = await ApiService.tarikTransaksi(url, branch, id);
    if (data == null) { _snack('Gagal menarik data: ${ApiService.lastError}'); return; }

    String itemsJson = data['detail_produk']?.toString() ?? '[]';
    if (itemsJson == '' || !itemsJson.startsWith('[')) {
      itemsJson = jsonEncode([{'nama': 'Tarik dari Sheet', 'qty': 1, 'harga': data['total']}]);
    }

    await DatabaseHelper.instance.simpanTransaksi({
      'id_transaksi': data['id'], 'tanggal': data['tanggal'], 'waktu': data['waktu'],
      'total': data['total'], 'metode': data['metode'],
      'items_json': itemsJson, 
      'status_sync': 1,
    });
    _snack('Transaksi $id berhasil ditarik ke HP');
    _loadRiwayat();
  }

  void _showChartBottomSheet() {
    final ranking = _peringkatProduk;
    if (ranking.isEmpty) { _snack('Belum ada produk terjual.'); return; }
    final maxQty = ranking.first.value['qty']!.toDouble();

    showModalBottomSheet<void>(
      context: context, isScrollControlled: true, backgroundColor: Colors.transparent,
      builder: (context) => Container(
        height: MediaQuery.of(context).size.height * 0.8,
        decoration: const BoxDecoration(color: Colors.white, borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
        child: Column(
          children: [
            Container(margin: const EdgeInsets.only(top: 12, bottom: 8), height: 4, width: 40, decoration: BoxDecoration(color: Colors.grey[300], borderRadius: BorderRadius.circular(2))),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                const Text('📊 Semua Produk Terjual', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
              ]),
            ),
            const Divider(),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.all(16), itemCount: ranking.length,
                itemBuilder: (context, index) {
                  final entry = ranking[index];
                  final qty = entry.value['qty']!;
                  final nominal = entry.value['nominal']!;
                  final percentage = max(5.0, (qty / maxQty) * 100);
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                        Expanded(child: Text('${index + 1}. ${entry.key} (${qty}x)', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14), maxLines: 1, overflow: TextOverflow.ellipsis)),
                        Text(_currencyFormat.format(nominal), style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.red, fontSize: 13)),
                      ]),
                      const SizedBox(height: 6),
                      LayoutBuilder(builder: (context, constraints) {
                        return Stack(children: [
                          Container(height: 10, width: double.infinity, decoration: BoxDecoration(color: Colors.grey[200], borderRadius: BorderRadius.circular(5))),
                          Container(height: 10, width: constraints.maxWidth * (percentage / 100), decoration: BoxDecoration(gradient: const LinearGradient(colors: [Color(0xFFD32F2F), Color(0xFFF44336)]), borderRadius: BorderRadius.circular(5))),
                        ]);
                      }),
                    ]),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _editTransaksi(Map<String, dynamic> trx) async {
    if (!_isOwner) return;

    final items = (jsonDecode(trx['items_json']) as List<dynamic>).map((item) => Map<String, dynamic>.from(item as Map)).toList();
    final method = ValueNotifier<String>(trx['metode']?.toString() ?? 'Tunai');
    
    DateTime currentDate;
    try {
      currentDate = DateTime.parse('${trx['tanggal']} ${trx['waktu']}');
    } catch (_) {
      currentDate = DateTime.now();
    }

    var saving = false;

    try {
      final updatedItems = await showDialog<List<Map<String, dynamic>>>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(builder: (context, setDialogState) {
          int total() => items.fold<int>(0, (sum, item) => sum + ((item['harga'] as num).toInt() * (item['qty'] as num).toInt()));
          
          return AlertDialog(
            title: Text('Edit Transaksi', style: const TextStyle(fontSize: 16)),
            content: SizedBox(width: double.maxFinite, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
              
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.calendar_today, color: Colors.blue),
                title: const Text('Tanggal Transaksi'),
                subtitle: Text(DateFormat('dd MMMM yyyy').format(currentDate), style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.black)),
                trailing: const Icon(Icons.edit, size: 16),
                onTap: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: currentDate,
                    firstDate: DateTime(2020),
                    lastDate: DateTime(2030),
                  );
                  if (picked != null) {
                    setDialogState(() => currentDate = picked);
                  }
                },
              ),
              const Divider(),

              ...items.asMap().entries.map((entry) {
                final index = entry.key;
                final item = entry.value;
                return ListTile(
                  contentPadding: EdgeInsets.zero, title: Text(item['nama'].toString()), subtitle: Text('${item['qty']} x ${_currencyFormat.format(item['harga'])}'),
                  trailing: SizedBox(width: 132, child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                    IconButton(onPressed: () => setDialogState(() { final qty = (item['qty'] as num).toInt(); if (qty > 1) { item['qty'] = qty - 1; } else { items.removeAt(index); } }), icon: const Icon(Icons.remove_circle_outline)),
                    Text('${item['qty']}'),
                    IconButton(onPressed: () => setDialogState(() => item['qty'] = (item['qty'] as num).toInt() + 1), icon: const Icon(Icons.add_circle_outline)),
                  ])),
                );
              }),
              const Divider(),
              Align(alignment: Alignment.centerRight, child: Text('Total: ${_currencyFormat.format(total())}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18))),
              const SizedBox(height: 8),
              
              ValueListenableBuilder<String>(valueListenable: method, builder: (context, value, _) => DropdownButtonFormField<String>(
                value: value.toLowerCase() == 'qris' ? 'QRIS' : (value.toLowerCase() == 'kris' ? 'QRIS' : 'Tunai'), 
                decoration: const InputDecoration(labelText: 'Metode pembayaran'), 
                items: const [DropdownMenuItem(value: 'Tunai', child: Text('Tunai')), DropdownMenuItem(value: 'QRIS', child: Text('QRIS'))], 
                onChanged: (v) { if (v != null) method.value = v; }
              )),
            ]))),
            actions: [
              TextButton(onPressed: saving ? null : () => Navigator.pop(dialogContext), child: const Text('Batal')),
              ElevatedButton(onPressed: saving || items.isEmpty ? null : () async {
                setDialogState(() => saving = true);
                final prefs = await SharedPreferences.getInstance();
                final url = prefs.getString('url_appscript') ?? '';
                final branch = prefs.getString('nama_cabang') ?? '';
                final kasir = prefs.getString('nama_kasir') ?? '';
                final id = trx['id_transaksi'].toString();
                final normalizedMethod = method.value == 'Kris' ? 'QRIS' : method.value;
                final newTotal = total();
                final resultItems = items.map((item) => Map<String, dynamic>.from(item)).toList();
                
                final newTanggal = DateFormat('yyyy-MM-dd').format(currentDate);
                final newWaktu = '00:00:00'; 

                await DatabaseHelper.instance.editTransaksi({
                  'id_transaksi': id, 
                  'tanggal': newTanggal, 
                  'waktu': newWaktu, 
                  'total': newTotal, 
                  'metode': normalizedMethod, 
                  'items_json': jsonEncode(resultItems), 
                  'status_sync': (trx['status_sync'] as num).toInt() == 1 ? 1 : 0
                });

                final wasSynced = (trx['status_sync'] as num).toInt() == 1;
                if (wasSynced && url.isNotEmpty) {
                  await DatabaseHelper.instance.enqueueSyncOperation(
                    id: id, 
                    action: 'upsert', 
                    payload: {
                      'action': 'simpanTransaksi', 
                      'id_transaksi': id, 
                      'nama_cabang': branch, 
                      'nama_kasir': kasir, 
                      'metode': normalizedMethod, 
                      'tanggal': newTanggal, 
                      'waktu': newWaktu, 
                      'items': resultItems
                    }
                  );
                }
                
                if (dialogContext.mounted) Navigator.pop(dialogContext, resultItems);
                
                if (wasSynced && url.isNotEmpty) {
                  unawaited(SyncService.instance.syncPending());
                }
              }, child: saving ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Simpan')),
            ],
          );
        }),
      );
      if (updatedItems == null || !mounted) return;
      await _loadRiwayat();
      _snack('Transaksi berhasil diperbarui');
    } finally { 
      // Biarkan kosong
    }
  }

  Future<void> _hapusTransaksi(Map<String, dynamic> trx) async {
    if (!_isOwner) return;

    final id = trx['id_transaksi'].toString();
    final confirm = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Hapus transaksi?'), 
      content: const Text('Transaksi akan dihapus dari aplikasi dan Google Sheets.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')), 
        ElevatedButton(style: ElevatedButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(ctx, true), child: const Text('Hapus'))
      ],
    )) ?? false;
    if (!confirm) return;

    setState(() => _sedangSinkron = true);

    final prefs = await SharedPreferences.getInstance();
    final url = prefs.getString('url_appscript') ?? '';
    final branch = prefs.getString('nama_cabang') ?? '';

    if (url.isEmpty) {
      _snack('URL Apps Script kosong!');
      setState(() => _sedangSinkron = false);
      return;
    }

    // Coba hapus ke server (PIN otomatis disisipkan oleh api_service)
    final serverOk = await ApiService.hapusTransaksi(url: url, namaCabang: branch, idTransaksi: id);
    
    if (serverOk) {
      await DatabaseHelper.instance.hapusTransaksi(id);
      _snack('Transaksi berhasil dihapus dari HP dan Sheet');
    } else {
      // Jika gagal karena internet mati atau server error, tampilkan pesan
      _snack('Gagal menghapus di server: ${ApiService.lastError}');
      // Data di HP TIDAK dihapus agar tidak terjadi selisih data
    }

    if (!mounted) return;
    setState(() => _sedangSinkron = false);
    await _loadRiwayat();
  }

  void _showStrukDialog(Map<String, dynamic> trx) {
    final items = (jsonDecode(trx['items_json']) as List<dynamic>)
        .map((item) => Map<String, dynamic>.from(item as Map))
        .toList();
    final total = (trx['total'] as num).toInt();
    final metode = trx['metode']?.toString() ?? 'Tunai';

    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Rincian Struk', textAlign: TextAlign.center),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('ID: ${trx['id_transaksi']}', style: const TextStyle(fontSize: 12, color: Colors.grey)),
                Text('Tanggal: ${trx['tanggal']} | ${trx['waktu']}', style: const TextStyle(fontSize: 12, color: Colors.grey)),
                const SizedBox(height: 8),
                const Divider(),
                
                ...items.map((item) {
                  final nama = item['nama'];
                  final qty = (item['qty'] as num).toInt();
                  final harga = (item['harga'] as num).toInt();
                  final subtotal = harga * qty;
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(child: Text('$qty x $nama', style: const TextStyle(fontSize: 14))),
                        Text(_currencyFormat.format(subtotal), style: const TextStyle(fontSize: 14)),
                      ],
                    ),
                  );
                }),
                
                const Divider(),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('TOTAL', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                    Text(_currencyFormat.format(total), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: Color(0xFFD32F2F))),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('METODE', style: TextStyle(fontSize: 12)),
                    Text(metode.toUpperCase(), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                  ],
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context), 
            child: const Text('Tutup')
          ),
          ElevatedButton.icon(
            onPressed: () async {
              final prefs = await SharedPreferences.getInstance();
              final printerAddress = prefs.getString('printer_address');
              
              if (printerAddress == null) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Printer belum dipilih. Pilih di menu Pengaturan.'))
                );
                return;
              }

              final printers = await PrinterService.getPrinters();
              BluetoothDevice? printer;
              for (final p in printers) {
                if (p.address == printerAddress) {
                  printer = p;
                  break;
                }
              }

              if (printer == null) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Printer tidak ditemukan. Pastikan Bluetooth menyala.'))
                );
                return;
              }

              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Mencetak struk...'))
              );

              final sukses = await PrinterService.cetakStruk(
                printer, 
                _namaCabang,
                _namaKasir, 
                trx['id_transaksi'].toString(), 
                items, 
                total, 
                total, 
                0,     
                metode
              );

              if (!context.mounted) return;
              Navigator.pop(context); 
              
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(sukses ? 'Struk berhasil dicetak!' : 'Gagal mencetak struk. Cek printer.'))
              );
            },
            icon: const Icon(Icons.print, color: Colors.white),
            label: const Text('Cetak Struk'),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFD32F2F),
              foregroundColor: Colors.white,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOmsetMetode(String label, int amount, IconData icon, Color color) => Row(children: [
    Icon(icon, size: 20, color: color), const SizedBox(width: 6), Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(label, style: const TextStyle(fontSize: 12)), Text(_currencyFormat.format(amount), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.bold, color: color))])),
  ]);

  Widget _buildTransactionCard(Map<String, dynamic> trx) {
    final status = (trx['status_sync'] as num).toInt();
    final isSynced = status == 1;
    final id = trx['id_transaksi'].toString();
    final isTunai = (trx['metode']?.toString().toLowerCase() ?? 'tunai') == 'tunai';
    
    String formattedDate = '';
    try {
      final date = DateTime.parse('${trx['tanggal']} ${trx['waktu']}');
      formattedDate = DateFormat('dd/MM • HH:mm').format(date);
    } catch (_) { formattedDate = '${trx['tanggal']} • ${trx['waktu']}'; }

    return Card(
      margin: const EdgeInsets.only(bottom: 8), elevation: 1, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => _showStrukDialog(trx),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          child: Row(
            children: [
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(_currencyFormat.format(trx['total']), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                const SizedBox(height: 4),
                Text(id, style: const TextStyle(fontSize: 11, color: Colors.grey), maxLines: 1, overflow: TextOverflow.ellipsis),
              ])),
              
              Row(children: [
                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(isSynced ? Icons.check_circle : Icons.cloud_upload, color: isSynced ? Colors.green : Colors.orange, size: 18),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: isTunai ? Colors.green[100] : Colors.blue[100],
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          isTunai ? 'TUNAI' : 'QRIS',
                          style: TextStyle(
                            fontSize: 10, 
                            fontWeight: FontWeight.bold,
                            color: isTunai ? Colors.green[800] : Colors.blue[800],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(formattedDate, style: const TextStyle(fontSize: 11, color: Colors.grey)),
                ]),
                if (_isOwner)
                  PopupMenuButton<String>(icon: const Icon(Icons.more_vert, color: Colors.grey), onSelected: (action) { if (action == 'edit') _editTransaksi(trx); if (action == 'delete') _hapusTransaksi(trx); }, itemBuilder: (context) => const [PopupMenuItem(value: 'edit', child: ListTile(dense: true, leading: Icon(Icons.edit), title: Text('Edit'))), PopupMenuItem(value: 'delete', child: ListTile(dense: true, leading: Icon(Icons.delete_outline, color: Colors.red), title: Text('Hapus')))]),
              ]),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ranking = _peringkatProduk;
    final topProduct = ranking.isNotEmpty ? ranking.first : null;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Riwayat Penjualan'), backgroundColor: const Color(0xFFD32F2F), foregroundColor: Colors.white,
        actions: [
          if (_sedangSinkron) 
            const Padding(padding: EdgeInsets.all(14), child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2)))
          else ...[
            IconButton(icon: const Icon(Icons.cloud_sync), tooltip: 'Sinkron transaksi', onPressed: _sinkronSemua),
            if (_isOwner)
              PopupMenuButton<String>(
                onSelected: (value) { if (value == 'paksa_hijau') _paksaHijau(); },
                itemBuilder: (context) => [const PopupMenuItem(value: 'paksa_hijau', child: Text('Paksa Sinkron (Hijau)'))],
              ),
          ]
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            child: Row(
              children: [
                if (_isOwner)
                  IconButton(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    icon: const Icon(Icons.chevron_left),
                    onPressed: () => _geserTanggal(-1),
                  ),
                Expanded(
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (_isOwner) ...[
                        ChoiceChip(
                          label: const Text('Hari Ini', style: TextStyle(fontSize: 12)),
                          selected: _filterAktif == 'Hari Ini',
                          onSelected: (_) { setState(() { _filterAktif = 'Hari Ini'; _selectedDate = DateTime.now(); }); _loadRiwayat(); },
                        ),
                        const SizedBox(width: 4),
                        ChoiceChip(
                          label: const Text('Bulan Ini', style: TextStyle(fontSize: 12)),
                          selected: _filterAktif == 'Bulan Ini',
                          onSelected: (_) { setState(() => _filterAktif = 'Bulan Ini'); _loadRiwayat(); },
                        ),
                        const SizedBox(width: 4),
                        ChoiceChip(
                          label: const Text('Custom', style: TextStyle(fontSize: 12)),
                          selected: _filterAktif == 'Custom',
                          onSelected: (_) async {
                            final pickedStart = await showDatePicker(context: context, initialDate: _customStartDate ?? DateTime.now(), firstDate: DateTime(2020), lastDate: DateTime(2030), helpText: 'Pilih Tanggal Mulai');
                            if (pickedStart == null) return;
                            
                            final pickedEnd = await showDatePicker(context: context, initialDate: _customEndDate ?? pickedStart, firstDate: pickedStart, lastDate: DateTime(2030), helpText: 'Pilih Tanggal Selesai');
                            if (pickedEnd == null) return;

                            setState(() {
                              _customStartDate = pickedStart;
                              _customEndDate = pickedEnd;
                              _filterAktif = 'Custom';
                            });
                            _loadRiwayat();
                          },
                        ),
                      ] else ...[
                        const Text('Transaksi Hari Ini', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.grey)),
                      ]
                    ],
                  ),
                ),
                if (_isOwner)
                  IconButton(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    icon: const Icon(Icons.chevron_right),
                    onPressed: () => _geserTanggal(1),
                  ),
              ],
            ),
          ),
          
          if (_filterAktif == 'Hari Ini' && _isOwner)
            Text('Tanggal: ${DateFormat('dd MMM yyyy').format(_selectedDate)}', style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.grey, fontSize: 12)),
          if (_filterAktif == 'Custom' && _customStartDate != null && _customEndDate != null)
            Text('Rentang: ${DateFormat('dd/MM/yy').format(_customStartDate!)} - ${DateFormat('dd/MM/yy').format(_customEndDate!)}', style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.grey, fontSize: 12)),

          if (_zombieIds.isNotEmpty)
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 8), padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: Colors.red[50], border: Border.all(color: Colors.red), borderRadius: BorderRadius.circular(8)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const Icon(Icons.warning_amber_rounded, color: Colors.red), const SizedBox(width: 8),
                  Expanded(child: Text('Terdapat ${_zombieIds.length} data di Sheet tapi tidak ada di HP.', style: const TextStyle(color: Colors.red, fontSize: 12, fontWeight: FontWeight.bold))),
                ]),
                const SizedBox(height: 8),
                ..._zombieIds.take(3).map((id) => Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(children: [
                    Expanded(child: Text(id, style: const TextStyle(fontSize: 11, color: Colors.black87))),
                    TextButton(onPressed: () => _hapusZombie(id), child: const Text('Hapus', style: TextStyle(fontSize: 11))),
                    TextButton(onPressed: () => _tarikZombie(id), child: const Text('Tarik', style: TextStyle(fontSize: 11))),
                  ]),
                )),
                if (_zombieIds.length > 3) Text('+ ${_zombieIds.length - 3} data lainnya...', style: const TextStyle(fontSize: 11, fontStyle: FontStyle.italic)),
              ]),
            ),

          Card(
            margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(children: [
                Row(children: [
                  const Icon(Icons.trending_up, color: Color(0xFFD32F2F)), const SizedBox(width: 10),
                  const Expanded(child: Text('Total Omset')),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(color: Colors.grey[200], borderRadius: BorderRadius.circular(12)),
                        child: Text('$_totalTransaksi Transaksi', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.black54)),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _labelHari, 
                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Color(0xFFD32F2F))
                      ),
                    ],
                  ),
                ]),
                const SizedBox(height: 4),
                Align(alignment: Alignment.centerLeft, child: Text(_currencyFormat.format(_totalOmset), style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFFD32F2F), fontSize: 22))),
                const Divider(height: 24),
                Row(children: [
                  Expanded(child: _buildOmsetMetode('Tunai', _totalTunai, Icons.payments_outlined, Colors.green)), const SizedBox(width: 12),
                  Expanded(child: _buildOmsetMetode('QRIS', _totalQris, Icons.qr_code_2, Colors.blue)),
                ]),
              ]),
            ),
          ),

          if (topProduct != null)
            GestureDetector(
              onTap: _showChartBottomSheet,
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4), padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                decoration: BoxDecoration(color: const Color(0xFFFFF8E1), border: Border.all(color: const Color(0xFFFFE082)), borderRadius: BorderRadius.circular(8)),
                child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Expanded(child: Text('🏆 Terlaris: ${topProduct.key} (${topProduct.value['qty']} terjual)', style: const TextStyle(fontWeight: FontWeight.w600, color: Color(0xFFF57F17)), maxLines: 1, overflow: TextOverflow.ellipsis)),
                  const Text('📊 Grafik >', style: TextStyle(color: Color(0xFFF57F17), fontWeight: FontWeight.bold, fontSize: 13)),
                ]),
              ),
            ),

          Expanded(
            child: _transaksiAktif.isEmpty
                ? const Center(child: Text('Tidak ada riwayat transaksi'))
                : ListView.builder(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8), itemCount: _transaksiAktif.length, itemBuilder: (context, index) => _buildTransactionCard(_transaksiAktif[index])),
          ),
        ],
      ),
    );
  }
}
