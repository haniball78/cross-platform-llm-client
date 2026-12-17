import 'package:flutter/widgets.dart';
import 'package:get/get.dart';

/// App UI localization: 10 languages, persisted choice, Arabic RTL.
/// Strings not yet keyed here keep their existing Arabic/English text
/// (honest fallback); every key below exists in all 10 locales.
class L10n {
  L10n._();

  static const supported = <String, String>{
    'ar': 'العربية',
    'en': 'English',
    'es': 'Español',
    'fr': 'Français',
    'de': 'Deutsch',
    'tr': 'Türkçe',
    'ru': 'Русский',
    'pt': 'Português',
    'hi': 'हिन्दी',
    'zh': '中文（简体）',
  };

  static final code = 'ar'.obs;

  static bool get isRtl => code.value == 'ar';
  static TextDirection get direction =>
      isRtl ? TextDirection.rtl : TextDirection.ltr;

  static String tr(String key) {
    final i = keys.indexOf(key);
    if (i < 0) return key;
    final table = _tables[code.value] ?? _tables['en']!;
    if (i < table.length && table[i].isNotEmpty) return table[i];
    return _tables['en']![i];
  }

  static const keys = <String>[
    'nav_chat', 'nav_models', 'nav_agent', 'nav_developer', 'nav_settings',
    'my_models', 'browse', 'cloud', 'image_settings', 'import',
    'general', 'appearance', 'language', 'haptics', 'chat_section',
    'inference_mode', 'local', 'system_prompt', 'default_word', 'custom',
    'model_parameters', 'stop_sequences', 'privacy_permissions', 'privacy',
    'permissions_background', 'performance', 'about', 'updates', 'device',
    'licenses', 'open_source', 'phone_agent', 'accessibility', 'on', 'off',
    'not_running', 'assistants', 'spaces', 'enable_spaces', 'manage_spaces',
    'create_bot', 'skills', 'tools', 'routines', 'agent_memory',
    'saved_facts', 'smart_planning', 'background_tasks', 'jobs', 'terminal',
    'browser', 'cli_tools', 'server', 'wireless_pairing', 'cluster', 'logs',
    'extra_guest_tools', 'cancel', 'save', 'delete', 'confirm', 'search',
    'image_generation', 'phone_agent_hint', 'developer_hint',
  ];

  static const _tables = <String, List<String>>{
    'ar': [
      'الدردشة', 'الموديلات', 'الوكيل', 'المطوّر', 'الإعدادات',
      'موديلاتي', 'تصفح', 'السحابة', 'إعدادات الصور', 'استيراد',
      'عام', 'المظهر', 'اللغة', 'الاهتزاز', 'المحادثة',
      'وضع الاستدلال', 'محلي', 'موجه النظام', 'الافتراضي', 'مخصص',
      'معلمات الموديل', 'تسلسلات الإيقاف', 'الخصوصية والأذونات', 'الخصوصية',
      'الأذونات والخلفية', 'الأداء', 'حول', 'التحديثات', 'الجهاز',
      'التراخيص', 'مفتوح المصدر', 'وكيل الهاتف', 'إمكانية الوصول', 'شغالة', 'مطفية',
      'غير مشغّلة', 'المساعدون', 'المساحات', 'تفعيل المساحات', 'إدارة المساحات',
      'إنشاء مساعد', 'المهارات', 'الأدوات', 'الروتينات', 'ذاكرة الوكيل',
      'الحقائق المحفوظة', 'التخطيط الذكي', 'مهام الخلفية', 'الوظائف', 'الطرفية',
      'المتصفح', 'أدوات CLI', 'الخادم', 'الاقتران اللاسلكي', 'الكلاستر', 'السجلات',
      'أدوات ضيف إضافية', 'إلغاء', 'حفظ', 'حذف', 'تأكيد', 'بحث',
      'توليد الصور', 'يقرأ شاشتك وينفذ مهام بموافقتك قبل الخطر', 'أدوات البرمجة والخادم بمكان واحد',
    ],
    'en': [
      'Chat', 'Models', 'Agent', 'Developer', 'Settings',
      'My models', 'Browse', 'Cloud', 'Image settings', 'Import',
      'General', 'Appearance', 'Language', 'Haptic feedback', 'Chat',
      'Inference mode', 'Local', 'System prompt', 'Default', 'Custom',
      'Model parameters', 'Stop sequences', 'Privacy & permissions', 'Privacy',
      'Permissions & background', 'Performance', 'About', 'Updates', 'Device',
      'Licenses', 'Open source', 'Phone agent', 'Accessibility', 'On', 'Off',
      'Not running', 'Assistants', 'Spaces', 'Enable spaces', 'Manage spaces',
      'Create bot', 'Skills', 'Tools', 'Routines', 'Agent memory',
      'Saved facts', 'Smart planning', 'Background tasks', 'Jobs', 'Terminal',
      'Browser', 'CLI tools', 'Server', 'Wireless pairing', 'Cluster', 'Logs',
      'Extra guest tools', 'Cancel', 'Save', 'Delete', 'Confirm', 'Search',
      'Image generation', 'Reads your screen and runs tasks, asking before anything risky', 'Programming and server tools in one place',
    ],
    'es': [
      'Chat', 'Modelos', 'Agente', 'Desarrollador', 'Ajustes',
      'Mis modelos', 'Explorar', 'Nube', 'Ajustes de imagen', 'Importar',
      'General', 'Apariencia', 'Idioma', 'Vibración', 'Chat',
      'Modo de inferencia', 'Local', 'Prompt del sistema', 'Predeterminado', 'Personalizado',
      'Parámetros del modelo', 'Secuencias de parada', 'Privacidad y permisos', 'Privacidad',
      'Permisos y fondo', 'Rendimiento', 'Acerca de', 'Actualizaciones', 'Dispositivo',
      'Licencias', 'Código abierto', 'Agente del teléfono', 'Accesibilidad', 'Activado', 'Desactivado',
      'Sin funcionar', 'Asistentes', 'Espacios', 'Activar espacios', 'Gestionar espacios',
      'Crear bot', 'Habilidades', 'Herramientas', 'Rutinas', 'Memoria del agente',
      'Datos guardados', 'Planificación inteligente', 'Tareas en segundo plano', 'Trabajos', 'Terminal',
      'Navegador', 'Herramientas CLI', 'Servidor', 'Emparejamiento inalámbrico', 'Clúster', 'Registros',
      'Herramientas extra del invitado', 'Cancelar', 'Guardar', 'Eliminar', 'Confirmar', 'Buscar',
      'Generación de imágenes', 'Lee tu pantalla y ejecuta tareas, preguntando antes de lo arriesgado', 'Herramientas de programación y servidor en un solo lugar',
    ],
    'fr': [
      'Chat', 'Modèles', 'Agent', 'Développeur', 'Paramètres',
      'Mes modèles', 'Parcourir', 'Cloud', "Paramètres d'image", 'Importer',
      'Général', 'Apparence', 'Langue', 'Vibration', 'Chat',
      "Mode d'inférence", 'Local', 'Prompt système', 'Par défaut', 'Personnalisé',
      'Paramètres du modèle', "Séquences d'arrêt", 'Confidentialité et autorisations', 'Confidentialité',
      'Autorisations et arrière-plan', 'Performance', 'À propos', 'Mises à jour', 'Appareil',
      'Licences', 'Open source', 'Agent du téléphone', 'Accessibilité', 'Activé', 'Désactivé',
      'Non démarré', 'Assistants', 'Espaces', 'Activer les espaces', 'Gérer les espaces',
      'Créer un bot', 'Compétences', 'Outils', 'Routines', "Mémoire de l'agent",
      'Faits enregistrés', 'Planification intelligente', 'Tâches en arrière-plan', 'Travaux', 'Terminal',
      'Navigateur', 'Outils CLI', 'Serveur', 'Appairage sans fil', 'Cluster', 'Journaux',
      "Outils invité supplémentaires", 'Annuler', 'Enregistrer', 'Supprimer', 'Confirmer', 'Rechercher',
      "Génération d'images", 'Lit votre écran et exécute des tâches, en demandant avant tout risque', 'Outils de programmation et serveur au même endroit',
    ],
    'de': [
      'Chat', 'Modelle', 'Agent', 'Entwickler', 'Einstellungen',
      'Meine Modelle', 'Durchsuchen', 'Cloud', 'Bildeinstellungen', 'Importieren',
      'Allgemein', 'Erscheinungsbild', 'Sprache', 'Vibration', 'Chat',
      'Inferenzmodus', 'Lokal', 'System-Prompt', 'Standard', 'Benutzerdefiniert',
      'Modellparameter', 'Stopp-Sequenzen', 'Datenschutz & Berechtigungen', 'Datenschutz',
      'Berechtigungen & Hintergrund', 'Leistung', 'Über', 'Updates', 'Gerät',
      'Lizenzen', 'Open Source', 'Telefon-Agent', 'Bedienungshilfen', 'Ein', 'Aus',
      'Läuft nicht', 'Assistenten', 'Spaces', 'Spaces aktivieren', 'Spaces verwalten',
      'Bot erstellen', 'Fähigkeiten', 'Werkzeuge', 'Routinen', 'Agenten-Gedächtnis',
      'Gespeicherte Fakten', 'Intelligente Planung', 'Hintergrundaufgaben', 'Jobs', 'Terminal',
      'Browser', 'CLI-Werkzeuge', 'Server', 'Drahtlose Kopplung', 'Cluster', 'Protokolle',
      'Extra Gast-Werkzeuge', 'Abbrechen', 'Speichern', 'Löschen', 'Bestätigen', 'Suchen',
      'Bilderzeugung', 'Liest deinen Bildschirm und führt Aufgaben aus, fragt vor Riskantem', 'Programmier- und Server-Werkzeuge an einem Ort',
    ],
    'tr': [
      'Sohbet', 'Modeller', 'Ajan', 'Geliştirici', 'Ayarlar',
      'Modellerim', 'Gözat', 'Bulut', 'Görüntü ayarları', 'İçe aktar',
      'Genel', 'Görünüm', 'Dil', 'Titreşim', 'Sohbet',
      'Çıkarım modu', 'Yerel', 'Sistem istemi', 'Varsayılan', 'Özel',
      'Model parametreleri', 'Durdurma dizileri', 'Gizlilik ve izinler', 'Gizlilik',
      'İzinler ve arka plan', 'Performans', 'Hakkında', 'Güncellemeler', 'Cihaz',
      'Lisanslar', 'Açık kaynak', 'Telefon ajanı', 'Erişilebilirlik', 'Açık', 'Kapalı',
      'Çalışmıyor', 'Asistanlar', 'Alanlar', 'Alanları etkinleştir', 'Alanları yönet',
      'Bot oluştur', 'Beceriler', 'Araçlar', 'Rutinler', 'Ajan belleği',
      'Kaydedilen bilgiler', 'Akıllı planlama', 'Arka plan görevleri', 'İşler', 'Terminal',
      'Tarayıcı', 'CLI araçları', 'Sunucu', 'Kablosuz eşleştirme', 'Küme', 'Günlükler',
      'Ek misafir araçları', 'İptal', 'Kaydet', 'Sil', 'Onayla', 'Ara',
      'Görüntü oluşturma', 'Ekranını okur ve görevleri çalıştırır, riskli şeylerden önce sorar', 'Programlama ve sunucu araçları tek yerde',
    ],
    'ru': [
      'Чат', 'Модели', 'Агент', 'Разработчик', 'Настройки',
      'Мои модели', 'Обзор', 'Облако', 'Настройки изображений', 'Импорт',
      'Общие', 'Внешний вид', 'Язык', 'Вибрация', 'Чат',
      'Режим вывода', 'Локально', 'Системный промпт', 'По умолчанию', 'Свой',
      'Параметры модели', 'Стоп-последовательности', 'Конфиденциальность и разрешения', 'Конфиденциальность',
      'Разрешения и фон', 'Производительность', 'О программе', 'Обновления', 'Устройство',
      'Лицензии', 'Открытый код', 'Телефонный агент', 'Спец. возможности', 'Вкл', 'Выкл',
      'Не работает', 'Ассистенты', 'Пространства', 'Включить пространства', 'Управление пространствами',
      'Создать бота', 'Навыки', 'Инструменты', 'Рутины', 'Память агента',
      'Сохранённые факты', 'Умное планирование', 'Фоновые задачи', 'Задания', 'Терминал',
      'Браузер', 'CLI-инструменты', 'Сервер', 'Беспроводное сопряжение', 'Кластер', 'Журналы',
      'Доп. инструменты гостя', 'Отмена', 'Сохранить', 'Удалить', 'Подтвердить', 'Поиск',
      'Генерация изображений', 'Читает экран и выполняет задачи, спрашивая перед рискованным', 'Инструменты программирования и сервера в одном месте',
    ],
    'pt': [
      'Chat', 'Modelos', 'Agente', 'Desenvolvedor', 'Configurações',
      'Meus modelos', 'Explorar', 'Nuvem', 'Configurações de imagem', 'Importar',
      'Geral', 'Aparência', 'Idioma', 'Vibração', 'Chat',
      'Modo de inferência', 'Local', 'Prompt do sistema', 'Padrão', 'Personalizado',
      'Parâmetros do modelo', 'Sequências de parada', 'Privacidade e permissões', 'Privacidade',
      'Permissões e segundo plano', 'Desempenho', 'Sobre', 'Atualizações', 'Dispositivo',
      'Licenças', 'Código aberto', 'Agente do telefone', 'Acessibilidade', 'Ligado', 'Desligado',
      'Não está rodando', 'Assistentes', 'Espaços', 'Ativar espaços', 'Gerenciar espaços',
      'Criar bot', 'Habilidades', 'Ferramentas', 'Rotinas', 'Memória do agente',
      'Fatos salvos', 'Planejamento inteligente', 'Tarefas em segundo plano', 'Trabalhos', 'Terminal',
      'Navegador', 'Ferramentas CLI', 'Servidor', 'Pareamento sem fio', 'Cluster', 'Registros',
      'Ferramentas extras do convidado', 'Cancelar', 'Salvar', 'Excluir', 'Confirmar', 'Buscar',
      'Geração de imagens', 'Lê sua tela e executa tarefas, perguntando antes de algo arriscado', 'Ferramentas de programação e servidor em um só lugar',
    ],
    'hi': [
      'चैट', 'मॉडल', 'एजेंट', 'डेवलपर', 'सेटिंग्स',
      'मेरे मॉडल', 'ब्राउज़ करें', 'क्लाउड', 'छवि सेटिंग्स', 'आयात करें',
      'सामान्य', 'रूप', 'भाषा', 'कंपन', 'चैट',
      'अनुमान मोड', 'स्थानीय', 'सिस्टम प्रॉम्प्ट', 'डिफ़ॉल्ट', 'कस्टम',
      'मॉडल पैरामीटर', 'रोक अनुक्रम', 'गोपनीयता और अनुमतियाँ', 'गोपनीयता',
      'अनुमतियाँ और पृष्ठभूमि', 'प्रदर्शन', 'बारे में', 'अपडेट', 'डिवाइस',
      'लाइसेंस', 'ओपन सोर्स', 'फ़ोन एजेंट', 'पहुँच-योग्यता', 'चालू', 'बंद',
      'चल नहीं रहा', 'सहायक', 'स्पेस', 'स्पेस चालू करें', 'स्पेस प्रबंधित करें',
      'बॉट बनाएँ', 'कौशल', 'उपकरण', 'रूटीन', 'एजेंट मेमोरी',
      'सहेजे तथ्य', 'स्मार्ट योजना', 'पृष्ठभूमि कार्य', 'नौकरियाँ', 'टर्मिनल',
      'ब्राउज़र', 'CLI उपकरण', 'सर्वर', 'वायरलेस पेयरिंग', 'क्लस्टर', 'लॉग',
      'अतिरिक्त गेस्ट उपकरण', 'रद्द करें', 'सहेजें', 'हटाएँ', 'पुष्टि करें', 'खोजें',
      'छवि निर्माण', 'आपकी स्क्रीन पढ़ता है और कार्य करता है, जोखिम से पहले पूछता है', 'प्रोग्रामिंग और सर्वर उपकरण एक ही जगह',
    ],
    'zh': [
      '聊天', '模型', '智能体', '开发者', '设置',
      '我的模型', '浏览', '云端', '图片设置', '导入',
      '通用', '外观', '语言', '振动反馈', '聊天',
      '推理模式', '本地', '系统提示词', '默认', '自定义',
      '模型参数', '停止序列', '隐私与权限', '隐私',
      '权限与后台', '性能', '关于', '更新', '设备',
      '许可证', '开源', '手机智能体', '无障碍', '开', '关',
      '未运行', '助手', '空间', '启用空间', '管理空间',
      '创建机器人', '技能', '工具', '例程', '智能体记忆',
      '已保存事实', '智能规划', '后台任务', '任务', '终端',
      '浏览器', 'CLI 工具', '服务器', '无线配对', '集群', '日志',
      '额外访客工具', '取消', '保存', '删除', '确认', '搜索',
      '图片生成', '读取你的屏幕并执行任务，危险操作前先询问', '编程与服务器工具集中一处',
    ],
  };

  /// Coverage for reporting/tests: keys present per locale.
  static Map<String, int> coverage() => {
        for (final e in _tables.entries)
          e.key: e.value.where((s) => s.isNotEmpty).length,
      };
}

extension L10nString on String {
  String get loc => L10n.tr(this);
}
