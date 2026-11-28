import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';

const String defaultBackendUrl = "https://recap-pro1.onrender.com";

void main() {
  runApp(const MovieRecapApp());
}

class MovieRecapApp extends StatelessWidget {
  const MovieRecapApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: "AI Movie Recap Pro",
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        useMaterial3: true,
      ),
      home: const RecapHomeScreen(),
    );
  }
}

class RecapHomeScreen extends StatefulWidget {
  const RecapHomeScreen({super.key});

  @override
  State<RecapHomeScreen> createState() => _RecapHomeScreenState();
}

class _RecapHomeScreenState extends State<RecapHomeScreen> {
  final TextEditingController _urlController =
      TextEditingController(text: defaultBackendUrl);
  final TextEditingController _partController =
      TextEditingController(text: "1");
  final TextEditingController _scriptController = TextEditingController(
    text:
        "ဒီဇာတ်ကားရဲ့ အစပိုင်းမှာ အဓိကဇာတ်ကောင်ဟာ မထင်မှတ်ထားတဲ့ စွန့်စားခန်းတစ်ခုထဲကို စတင်ဝင်ရောက်လာခဲ့ပါတယ်။",
  );

  String _selectedVoice = "male";
  String _selectedEmotion = "dramatic";
  File? _selectedVideo;
  String _statusMessage = "Server အခြေအနေ စစ်ဆေးရန် အသင့်ဖြစ်ပါပြီ။";
  bool _isBusy = false;
  String? _lastSavedPath;

  Future<void> _checkHealth() async {
    final baseUrl = _urlController.text.trim().replaceAll(RegExp(r'/+$'), "");
    setState(() {
      _isBusy = true;
      _statusMessage = "Backend Server ကို ချိတ်ဆက်နေပါတယ်...";
    });
    try {
      final resp = await http
          .get(Uri.parse("$baseUrl/"))
          .timeout(const Duration(seconds: 30));
      setState(() {
        _statusMessage = resp.statusCode == 200
            ? "Server Live ဖြစ်ပါတယ်:\n${resp.body}"
            : "Error (${resp.statusCode}): ${resp.body}";
      });
    } catch (e) {
      setState(() {
        _statusMessage = "ချိတ်ဆက်မှု မအောင်မြင်ပါ: $e";
      });
    } finally {
      setState(() {
        _isBusy = false;
      });
    }
  }

  Future<void> _pickVideo() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.video,
    );
    if (result != null && result.files.single.path != null) {
      setState(() {
        _selectedVideo = File(result.files.single.path!);
        _statusMessage = "ရွေးချယ်ထားသော ဗီဒီယို: ${_selectedVideo!.path}";
      });
    }
  }

  Future<void> _renderPart() async {
    if (_selectedVideo == null) {
      setState(() {
        _statusMessage = "ကျေးဇူးပြု၍ ဗီဒီယိုဖိုင် တစ်ခုကို အရင်ရွေးချယ်ပါ။";
      });
      return;
    }
    final scriptText = _scriptController.text.trim();
    if (scriptText.isEmpty) {
      setState(() {
        _statusMessage = "ကျေးဇူးပြု၍ မြန်မာ Recap စာသား ထည့်သွင်းပါ။";
      });
      return;
    }

    final baseUrl = _urlController.text.trim().replaceAll(RegExp(r'/+$'), "");
    final partNum = int.tryParse(_partController.text.trim()) ?? 1;

    final scenesPayload = [
      {
        "scene_index": 1,
        "text": scriptText,
        "voice": _selectedVoice,
        "emotion": _selectedEmotion,
      }
    ];

    setState(() {
      _isBusy = true;
      _statusMessage =
          "Part $partNum ကို Render လုပ်နေပါတယ် (Voiceover + Burmese Subtitle)...";
    });

    try {
      final request = http.MultipartRequest(
        "POST",
        Uri.parse("$baseUrl/render-part"),
      );
      request.fields["part_number"] = partNum.toString();
      request.fields["scenes_json"] = jsonEncode(scenesPayload);
      request.files.add(
        await http.MultipartFile.fromPath(
          "video_file",
          _selectedVideo!.path,
        ),
      );

      final streamedResponse = await request.send();
      final response = await http.Response.fromStream(streamedResponse);

      if (response.statusCode == 200) {
        final dir = await getExternalStorageDirectory() ??
            await getApplicationDocumentsDirectory();
        final outFile = File("${dir.path}/recap_part_$partNum.mp4");
        await outFile.writeAsBytes(response.bodyBytes);

        setState(() {
          _lastSavedPath = outFile.path;
          _statusMessage = "ပြီးစီးပါပြီ။ သိမ်းဆည်းပြီးသော ဖိုင်:\n${outFile.path}";
        });
      } else {
        setState(() {
          _statusMessage =
              "Render မအောင်မြင်ပါ (${response.statusCode}):\n${response.body}";
        });
      }
    } catch (e) {
      setState(() {
        _statusMessage = "အမှားအယွင်း ဖြစ်ပေါ်ခဲ့ပါတယ်: $e";
      });
    } finally {
      setState(() {
        _isBusy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("AI Movie Recap Pro"),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _urlController,
              decoration: const InputDecoration(
                labelText: "Backend Server URL",
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: _isBusy ? null : _checkHealth,
              icon: const Icon(Icons.cloud_done),
              label: const Text("Server Health စစ်ဆေးရန်"),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<String>(
                    value: _selectedVoice,
                    decoration: const InputDecoration(
                      labelText: "အသံ (Voice)",
                      border: OutlineInputBorder(),
                    ),
                    items: const [
                      DropdownMenuItem(value: "male", child: Text("ကျား (Male)")),
                      DropdownMenuItem(value: "female", child: Text("မ (Female)")),
                      DropdownMenuItem(value: "child", child: Text("ကလေး (Child)")),
                    ],
                    onChanged: (val) {
                      if (val != null) setState(() => _selectedVoice = val);
                    },
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: DropdownButtonFormField<String>(
                    value: _selectedEmotion,
                    decoration: const InputDecoration(
                      labelText: "ခံစားချက် (Emotion)",
                      border: OutlineInputBorder(),
                    ),
                    items: const [
                      DropdownMenuItem(value: "neutral", child: Text("Neutral")),
                      DropdownMenuItem(value: "dramatic", child: Text("Dramatic")),
                      DropdownMenuItem(value: "excited", child: Text("Excited")),
                      DropdownMenuItem(value: "sad", child: Text("Sad")),
                      DropdownMenuItem(value: "suspense", child: Text("Suspense")),
                    ],
                    onChanged: (val) {
                      if (val != null) setState(() => _selectedEmotion = val);
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _partController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: "Part Number (ဥပမာ - 1, 2, 3)",
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _scriptController,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: "မြန်မာ Recap စာသား (Voiceover & Subtitle)",
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              onPressed: _isBusy ? null : _pickVideo,
              icon: const Icon(Icons.video_library),
              label: Text(
                _selectedVideo == null
                    ? "ဗီဒီယိုဖိုင် ရွေးချယ်ရန်"
                    : "ရွေးပြီး: ${_selectedVideo!.path.split('/').last}",
              ),
            ),
            const SizedBox(height: 10),
            FilledButton.icon(
              onPressed: _isBusy ? null : _renderPart,
              icon: _isBusy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.movie_creation),
              label: Text(_isBusy ? "Render လုပ်နေပါတယ်..." : "Part ဗီဒီယို Render လုပ်ရန်"),
            ),
            if (_lastSavedPath != null) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () => OpenFilex.open(_lastSavedPath!),
                icon: const Icon(Icons.play_circle),
                label: const Text("ထွက်လာသော ဗီဒီယို ဖွင့်ကြည့်ရန်"),
              ),
            ],
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.grey.shade100,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.grey.shade300),
              ),
              child: Text(_statusMessage),
            ),
          ],
        ),
      ),
    );
  }
}
