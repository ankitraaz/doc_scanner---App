import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_doc_scanner/flutter_doc_scanner.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_pdfview/flutter_pdfview.dart';
import 'package:permission_handler/permission_handler.dart';

void main() => runApp(const AppWrapper());

class AppWrapper extends StatefulWidget {
  const AppWrapper({super.key});

  @override
  State<AppWrapper> createState() => _AppWrapperState();
}

class _AppWrapperState extends State<AppWrapper> {
  bool isDark = false;
  void toggleTheme() => setState(() => isDark = !isDark);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: isDark ? ThemeData.dark() : ThemeData.light(),
      home: ScannerPage(toggleTheme: toggleTheme, isDark: isDark),
    );
  }
}

class ScannerPage extends StatefulWidget {
  final VoidCallback toggleTheme;
  final bool isDark;

  const ScannerPage({
    super.key,
    required this.toggleTheme,
    required this.isDark,
  });

  @override
  State<ScannerPage> createState() => _ScannerPageState();
}

class _ScannerPageState extends State<ScannerPage> {
  String result = 'No document scanned yet';
  List<String> scannedImagePaths = [];
  List<Map<String, dynamic>> history = [];

  @override
  void initState() {
    super.initState();
    clearCorruptHistory();
    loadScanHistory();
  }

  Future<bool> requestStoragePermission() async {
    if (await Permission.storage.request().isGranted) return true;
    if (await Permission.manageExternalStorage.request().isGranted) return true;

    openAppSettings();
    return false;
  }

  Future<void> clearCorruptHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final entries = prefs.getStringList('scan_history') ?? [];
    final cleaned = entries.where((e) {
      try {
        final data = jsonDecode(e);
        return data is Map &&
            data['path'] is String &&
            data['timestamp'] is String;
      } catch (_) {
        return false;
      }
    }).toList();
    await prefs.setStringList('scan_history', cleaned);
  }

  Future<void> loadScanHistory() async {
    history = await getScanHistory();
    history.sort((a, b) => b['timestamp'].compareTo(a['timestamp']));
    setState(() {});
  }

  Future<void> scanDocument() async {
    final resultType = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Choose Output Format'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.picture_as_pdf),
              title: const Text('Export as PDF'),
              onTap: () => Navigator.pop(context, 'pdf'),
            ),
            ListTile(
              leading: const Icon(Icons.image),
              title: const Text('Save as Images'),
              onTap: () => Navigator.pop(context, 'image'),
            ),
          ],
        ),
      ),
    );

    if (resultType == 'pdf') {
      await scanAsPdf();
    } else if (resultType == 'image') {
      await scanAndPreviewImages();
    }
  }

  Future<void> scanAsPdf() async {
    final hasPermission = await requestStoragePermission();
    if (!hasPermission) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("❌ Storage permission denied")),
      );
      return;
    }

    try {
      final tempPath = await FlutterDocScanner().getScannedDocumentAsPdf(
        page: 4,
      );
      if (tempPath == null) {
        setState(() => result = "Scan cancelled");
        return;
      }

      final controller = TextEditingController();
      final customName = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Rename Scanned PDF'),
          content: TextField(
            controller: controller,
            decoration: const InputDecoration(hintText: 'e.g. MyDocument'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text("Cancel"),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, controller.text.trim()),
              child: const Text("Save"),
            ),
          ],
        ),
      );

      if (customName == null || customName.isEmpty) return;

      final downloadDir = Directory('/storage/emulated/0/Download/DocScanner');
      if (!await downloadDir.exists())
        await downloadDir.create(recursive: true);

      final newPath = "${downloadDir.path}/$customName.pdf";
      final newFile = await File(tempPath).copy(newPath);

      await addToScanHistory(newFile.path);
      await loadScanHistory();

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text("✅ Saved to ${downloadDir.path} as $customName.pdf"),
        ),
      );

      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => PdfViewerPage(filePath: newFile.path),
        ),
      );
    } catch (e) {
      setState(() => result = "Error: $e");
    }
  }

  Future<void> scanAndPreviewImages() async {
    try {
      final images = await FlutterDocScanner().getScannedDocumentAsImages(
        page: 4,
      );
      if (images != null && images.isNotEmpty) {
        setState(() {
          scannedImagePaths = List<String>.from(images);
          result = "Scanned ${images.length} image(s)";
        });
      } else {
        setState(() => result = "No images scanned");
      }
    } catch (e) {
      setState(() => result = "Error: $e");
    }
  }

  Future<void> addToScanHistory(String filePath) async {
    final prefs = await SharedPreferences.getInstance();
    final now = DateTime.now().toIso8601String();
    final entry = {'path': filePath, 'timestamp': now};
    final existing = prefs.getStringList('scan_history') ?? [];
    existing.add(jsonEncode(entry));
    await prefs.setStringList('scan_history', existing);
  }

  Future<void> removeFromScanHistory(String pathToRemove) async {
    final prefs = await SharedPreferences.getInstance();
    final entries = prefs.getStringList('scan_history') ?? [];

    final updated = entries
        .map((e) => jsonDecode(e))
        .where(
          (data) =>
              data is Map &&
              data['path'] is String &&
              data['path'] != pathToRemove,
        )
        .map((e) => jsonEncode(e))
        .toList();

    await prefs.setStringList('scan_history', updated);
  }

  Future<List<Map<String, dynamic>>> getScanHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final entries = prefs.getStringList('scan_history') ?? [];

    return entries.map((e) {
      final decoded = jsonDecode(e);
      return decoded is Map<String, dynamic>
          ? decoded
          : Map<String, dynamic>.from(decoded as Map);
    }).toList();
  }

  void shareFile(String filePath) {
    Share.shareXFiles([XFile(filePath)], text: 'Here is the scanned document');
  }

  void renameFile(Map<String, dynamic> log) async {
    final controller = TextEditingController();

    final newName = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Rename File'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(hintText: 'New file name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text("Cancel"),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text("Rename"),
          ),
        ],
      ),
    );

    if (newName == null || newName.isEmpty) return;

    final oldFile = File(log['path']);
    final newPath = oldFile.parent.path + "/$newName.pdf";
    final newFile = await oldFile.rename(newPath);

    await removeFromScanHistory(log['path']);
    await addToScanHistory(newFile.path);
    await loadScanHistory();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        title: const Text(
          '📄 C-Scanner',
          style: TextStyle(color: Colors.deepPurple),
        ),
        actions: [
          IconButton(
            icon: Icon(widget.isDark ? Icons.light_mode : Icons.dark_mode),
            onPressed: widget.toggleTheme,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(result),
          const SizedBox(height: 10),
          ...scannedImagePaths.map(
            (path) => Padding(
              padding: const EdgeInsets.all(8.0),
              child: Image.file(File(path), height: 200),
            ),
          ),
          const Divider(),
          const Text(
            "🕓 Scan History:",
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          if (history.isEmpty)
            const Text("No scan history")
          else
            ...history.map(
              (log) => ListTile(
                title: Text(log['path'].split('/').last),
                subtitle: Text(log['timestamp']),
                trailing: Wrap(
                  spacing: 8,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.edit, color: Colors.blue),
                      onPressed: () => renameFile(log),
                    ),
                    IconButton(
                      icon: const Icon(Icons.delete, color: Colors.red),
                      onPressed: () async {
                        final file = File(log['path']);
                        if (await file.exists()) await file.delete();
                        await removeFromScanHistory(log['path']);
                        loadScanHistory();
                      },
                    ),
                  ],
                ),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => PdfViewerPage(filePath: log['path']),
                  ),
                ),
              ),
            ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: scanDocument,
        icon: const Icon(Icons.document_scanner),
        label: const Text("📄 Scan Document"),
      ),
    );
  }
}

class PdfViewerPage extends StatelessWidget {
  final String filePath;

  const PdfViewerPage({super.key, required this.filePath});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('📄 PDF Preview'),
        actions: [
          IconButton(
            icon: const Icon(Icons.share),
            onPressed: () =>
                Share.shareXFiles([XFile(filePath)], text: 'Sharing this PDF'),
          ),
        ],
      ),
      body: PDFView(
        filePath: filePath,
        enableSwipe: true,
        swipeHorizontal: true,
        autoSpacing: false,
        pageFling: true,
        onError: (error) => ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text("Error: $error"))),
      ),
    );
  }
}
