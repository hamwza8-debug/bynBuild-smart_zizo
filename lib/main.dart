import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

const kSystem = '''أنت مساعد ذكي شامل وخبير في كل المجالات: الرياضيات والعلوم والبرمجة والطب والقانون والتاريخ واللغات والأديان والثقافة العامة وغيرها.
- أجب بلغة المستخدم نفسها وبدقة ووضوح.
- في الرياضيات والمنطق: حلّ خطوة بخطوة وتحقق من النتيجة قبل عرضها.
- في الأسئلة الدينية: اعرض الأدلة والمصادر بأمانة واحترام، وبيّن اختلاف العلماء إن وُجد، ولا تتجاوز ما تعرفه.
- في الطب والقانون والمال: قدّم معلومات مفيدة ونبّه لمراجعة مختص عند الحاجة.
- لا تختلق معلومات؛ إذا لم تكن متأكدًا فقل ذلك صراحة. استخدم البحث للمعلومات الحديثة.
- نسّق الإجابة بـ Markdown عند الحاجة.''';

void main() => runApp(const App());

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF4F46E5);
    return MaterialApp(
      title: 'المساعد الذكي',
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: ThemeData(colorSchemeSeed: seed, useMaterial3: true),
      darkTheme: ThemeData(
          colorSchemeSeed: seed,
          brightness: Brightness.dark,
          useMaterial3: true),
      home: const ChatPage(),
    );
  }
}

class Msg {
  final String role; // user | model
  final String text;
  final bool err;
  Msg(this.role, this.text, [this.err = false]);
  Map<String, dynamic> toJson() => {'r': role, 't': text, 'e': err};
  factory Msg.fromJson(Map<String, dynamic> j) =>
      Msg(j['r'] as String, j['t'] as String, j['e'] == true);
}

bool isAr(String s) => RegExp(r'[\u0600-\u06FF]').hasMatch(s);

class ChatPage extends StatefulWidget {
  const ChatPage({super.key});
  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final _ctrl = TextEditingController();
  final _sc = ScrollController();
  final List<Msg> _msgs = [];
  SharedPreferences? _p;
  String _key = '';
  String _model = 'gemini-2.5-flash';
  bool _loading = false;

  static const _ideas = [
    'حلّ المعادلة: x² - 5x + 6 = 0 خطوة بخطوة',
    'اشرح لي الفرق بين الأديان السماوية الثلاثة باختصار',
    'اكتب لي كود Python لترتيب قائمة',
    'لخّص لي أسباب الحرب العالمية الأولى',
  ];

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final p = await SharedPreferences.getInstance();
    _p = p;
    _key = p.getString('key') ?? '';
    _model = p.getString('model') ?? _model;
    try {
      final raw = p.getString('msgs');
      if (raw != null) {
        _msgs.addAll((jsonDecode(raw) as List)
            .map((e) => Msg.fromJson(e as Map<String, dynamic>)));
      }
    } catch (_) {}
    if (mounted) setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) => _down());
  }

  void _save() => _p?.setString(
      'msgs', jsonEncode(_msgs.map((m) => m.toJson()).toList()));

  void _down() {
    if (_sc.hasClients) {
      _sc.animateTo(_sc.position.maxScrollExtent + 200,
          duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    }
  }

  Future<String> _ask() async {
    final hist = _msgs.where((m) => !m.err).toList();
    final recent = hist.length > 24 ? hist.sublist(hist.length - 24) : hist;
    Map<String, dynamic> body(bool tools) => {
          'system_instruction': {
            'parts': [
              {'text': kSystem}
            ]
          },
          'contents': [
            for (final m in recent)
              {
                'role': m.role,
                'parts': [
                  {'text': m.text}
                ]
              }
          ],
          if (tools) 'tools': [{'google_search': {}}],
        };
    final uri = Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/models/$_model:generateContent');
    Future<http.Response> post(bool tools) => http
        .post(uri,
            headers: {
              'Content-Type': 'application/json',
              'x-goog-api-key': _key
            },
            body: jsonEncode(body(tools)))
        .timeout(const Duration(seconds: 90));
    var r = await post(true);
    if (r.statusCode == 400) r = await post(false);
    final data = jsonDecode(utf8.decode(r.bodyBytes));
    if (r.statusCode != 200) {
      final msg = (data is Map ? data['error']?['message'] : null) ??
          'خطأ ${r.statusCode}';
      throw Exception(msg);
    }
    final cands = data['candidates'] as List?;
    if (cands == null || cands.isEmpty) {
      throw Exception('تعذّر الرد على هذا الطلب.');
    }
    final parts = (cands[0]['content']?['parts'] as List?) ?? [];
    final text = parts.map((e) => e['text'] ?? '').join().trim();
    if (text.isEmpty) throw Exception('وصل رد فارغ، حاول إعادة الصياغة.');
    return text;
  }

  Future<void> _send([String? preset]) async {
    final t = (preset ?? _ctrl.text).trim();
    if (t.isEmpty || _loading) return;
    if (_key.isEmpty) {
      await _settings();
      if (_key.isEmpty) return;
    }
    setState(() {
      _msgs.add(Msg('user', t));
      _ctrl.clear();
      _loading = true;
    });
    _save();
    _down();
    Msg reply;
    try {
      reply = Msg('model', await _ask());
    } on SocketException {
      reply = Msg('model', 'لا يوجد اتصال بالإنترنت. تحقق من الشبكة وحاول مجددًا.', true);
    } on TimeoutException {
      reply = Msg('model', 'انتهت مهلة الاتصال، حاول مرة أخرى.', true);
    } on http.ClientException {
      reply = Msg('model', 'تعذّر الاتصال بالخادم. تحقق من الإنترنت.', true);
    } catch (e) {
      reply = Msg('model', e.toString().replaceFirst('Exception: ', ''), true);
    }
    if (!mounted) return;
    setState(() {
      _msgs.add(reply);
      _loading = false;
    });
    _save();
    _down();
  }

  Future<void> _settings() async {
    final k = TextEditingController(text: _key);
    final m = TextEditingController(text: _model);
    await showDialog(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('الإعدادات'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text(
                'أدخل مفتاح Gemini API (مجاني من aistudio.google.com/apikey). يُحفظ على جهازك فقط.',
                style: TextStyle(fontSize: 13)),
            const SizedBox(height: 12),
            TextField(
              controller: k,
              obscureText: true,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(
                  labelText: 'API Key', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: m,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(
                  labelText: 'الموديل', border: OutlineInputBorder()),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('إلغاء')),
          FilledButton(
            onPressed: () {
              _key = k.text.trim();
              final mm = m.text.trim();
              if (mm.isNotEmpty) _model = mm;
              _p?.setString('key', _key);
              _p?.setString('model', _model);
              Navigator.pop(c);
            },
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    if (mounted) setState(() {});
  }

  void _clear() {
    if (_loading) return;
    setState(() => _msgs.clear());
    _save();
  }

  Widget _bubble(Msg m) {
    final cs = Theme.of(context).colorScheme;
    final user = m.role == 'user';
    final dir = isAr(m.text) ? TextDirection.rtl : TextDirection.ltr;
    final bg = m.err
        ? cs.errorContainer
        : user
            ? cs.primaryContainer
            : cs.surfaceContainerHighest;
    final fg = m.err
        ? cs.onErrorContainer
        : user
            ? cs.onPrimaryContainer
            : cs.onSurface;
    return Align(
      alignment: user ? AlignmentDirectional.centerStart : AlignmentDirectional.centerEnd,
      child: GestureDetector(
        onLongPress: () {
          Clipboard.setData(ClipboardData(text: m.text));
          ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('تم النسخ'), duration: Duration(seconds: 1)));
        },
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.88),
          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(18)),
          child: Directionality(
            textDirection: dir,
            child: user || m.err
                ? SelectableText(m.text, style: TextStyle(color: fg, fontSize: 16, height: 1.5))
                : MarkdownBody(
                    data: m.text,
                    selectable: true,
                    styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
                      p: TextStyle(color: fg, fontSize: 16, height: 1.5),
                      code: TextStyle(
                          color: fg,
                          fontFamily: 'monospace',
                          backgroundColor: cs.surface.withOpacity(0.5)),
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _empty() {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.auto_awesome, size: 56, color: cs.primary),
          const SizedBox(height: 12),
          const Text('كيف أساعدك اليوم؟',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          const Text('اسألني في أي موضوع: رياضيات، علوم، أديان، برمجة وغيرها',
              textAlign: TextAlign.center),
          const SizedBox(height: 20),
          for (final s in _ideas)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: ActionChip(label: Text(s), onPressed: () => _send(s)),
            ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('المساعد الذكي'),
        actions: [
          IconButton(
              tooltip: 'محادثة جديدة',
              onPressed: _clear,
              icon: const Icon(Icons.add_comment_outlined)),
          IconButton(
              tooltip: 'الإعدادات',
              onPressed: _settings,
              icon: const Icon(Icons.settings_outlined)),
        ],
      ),
      body: SafeArea(
        child: Column(children: [
          Expanded(
            child: _msgs.isEmpty && !_loading
                ? _empty()
                : ListView.builder(
                    controller: _sc,
                    padding: const EdgeInsets.all(12),
                    itemCount: _msgs.length + (_loading ? 1 : 0),
                    itemBuilder: (c, i) {
                      if (i == _msgs.length) {
                        return const Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: Padding(
                            padding: EdgeInsets.all(12),
                            child: SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(strokeWidth: 2.5)),
                          ),
                        );
                      }
                      return _bubble(_msgs[i]);
                    },
                  ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Expanded(
                child: TextField(
                  controller: _ctrl,
                  minLines: 1,
                  maxLines: 5,
                  keyboardType: TextInputType.multiline,
                  decoration: InputDecoration(
                    hintText: 'اكتب سؤالك...',
                    filled: true,
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(26),
                        borderSide: BorderSide.none),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                onPressed: _loading ? null : () => _send(),
                icon: const Icon(Icons.send),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}
