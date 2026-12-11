import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/models/agent_skill.dart';
import 'package:privatelm/services/skill_file_parser.dart';
import 'package:privatelm/services/skill_loader.dart';
import 'package:privatelm/services/tool_registry.dart';

/// Agent skills, Part B — the SKILL.md parser and the asset loader.
///
/// The parser is pure Dart: frontmatter + body into an AgentSkill,
/// with clear errors for a missing block, a missing required field,
/// and a bad category (never a silent fallback). The loader
/// discovers files from the asset manifest with a hardcoded-slug
/// fallback, and is injectable so tests pass fake asset text.
const _validFile = '''
---
name: Diagnose and Fix
description: Diagnose a failure and fix its root cause.
category: cli
triggers: fix, error, crash
tools: guestShell, guestRead
guestTools: python3, curl, jq
---

# Diagnose and Fix

Read the logs and code first.
Never fake a fix.
''';

void main() {
  group('parser', () {
    test('parses frontmatter + body into a built-in skill', () {
      final skill = parseSkillFile('diagnose-and-fix', _validFile,
          sortOrder: 3);

      expect(skill.id, 'agent_skill_diagnose-and-fix');
      expect(skill.name, 'Diagnose and Fix');
      expect(skill.description, 'Diagnose a failure and fix its root cause.');
      expect(skill.category, AgentSkillCategory.cli);
      expect(skill.triggers, ['fix', 'error', 'crash']);
      expect(skill.allowedTools, ['guestShell', 'guestRead']);
      expect(skill.guestTools, ['python3', 'curl', 'jq']);
      expect(skill.instructions, contains('Read the logs and code first.'));
      expect(skill.instructions, contains('Never fake a fix.'));
      expect(skill.isBuiltIn, isTrue);
      expect(skill.enabled, isTrue);
      expect(skill.sortOrder, 3);
    });

    test('bracket lists and empty triggers/tools parse cleanly', () {
      final skill = parseSkillFile(
        'create-image',
        '''
---
name: Create an Image
description: Make images.
category: media
triggers: [image, picture]
tools: []
---

Make images from chat.
''',
      );
      expect(skill.triggers, ['image', 'picture']);
      expect(skill.allowedTools, isEmpty);
      expect(skill.category, AgentSkillCategory.media);
    });

    test('missing triggers/tools/guestTools default to empty lists', () {
      final skill = parseSkillFile(
        'plain',
        '''
---
name: Plain
description: Plain skill.
category: planning
---

Do the work.
''',
      );
      expect(skill.triggers, isEmpty);
      expect(skill.allowedTools, isEmpty);
      // No guestTools line: empty list, never an error.
      expect(skill.guestTools, isEmpty);
    });

    test('guestTools bracket list and duplicates parse like tools', () {
      final skill = parseSkillFile(
        'x',
        '---\nname: X\ndescription: y\ncategory: cli\n'
        'guestTools: [python3, python3, curl]\n---\n\nBody.\n',
      );
      expect(skill.guestTools, ['python3', 'curl']);
    });

    test('missing frontmatter block is a clear error', () {
      expect(
        () => parseSkillFile('x', '# No frontmatter\n\nBody.\n'),
        throwsA(isA<FormatException>().having(
            (e) => e.message, 'message', contains('frontmatter'))),
      );
      expect(
        () => parseSkillFile(
            'x', '---\nname: X\ndescription: y\ncategory: phone\n'),
        throwsA(isA<FormatException>().having((e) => e.message,
            'message', contains('never closed'))),
      );
    });

    test('missing name/description/category/body is a clear error', () {
      expect(
        () => parseSkillFile('x', '---\ndescription: y\ncategory: phone\n---\n\nBody.\n'),
        throwsFormatException,
      );
      expect(
        () => parseSkillFile('x', '---\nname: X\ncategory: phone\n---\n\nBody.\n'),
        throwsFormatException,
      );
      expect(
        () => parseSkillFile('x', '---\nname: X\ndescription: y\n---\n\nBody.\n'),
        throwsFormatException,
      );
      expect(
        () => parseSkillFile(
            'x', '---\nname: X\ndescription: y\ncategory: phone\n---\n\n'),
        throwsFormatException,
      );
    });

    test('bad category is an error, never a silent fallback', () {
      expect(
        () => parseSkillFile(
          'x',
          '---\nname: X\ndescription: y\ncategory: nope\n---\n\nBody.\n',
        ),
        throwsA(isA<FormatException>().having((e) => e.message,
            'message', contains('unknown category "nope"'))),
      );
    });

    test('a frontmatter line without a key is an error', () {
      expect(
        () => parseSkillFile(
          'x',
          '---\nname: X\njust-a-line\ndescription: y\ncategory: phone\n---\n\nBody.\n',
        ),
        throwsFormatException,
      );
    });

    test('duplicate list entries collapse, order kept', () {
      final skill = parseSkillFile(
        'x',
        '---\nname: X\ndescription: y\ncategory: files\n'
        'triggers: file, read, file\ntools: guestRead, guestRead\n---\n\nBody.\n',
      );
      expect(skill.triggers, ['file', 'read']);
      expect(skill.allowedTools, ['guestRead']);
    });
  });

  group('loader — injected assets', () {
    test('discovers from the manifest list and parses in catalog order',
        () async {
      final files = {
        'assets/skills/research-and-answer/SKILL.md': _validFile.replaceAll(
            'Diagnose and Fix', 'Research and Answer').replaceAll(
            'category: cli', 'category: browser'),
        'assets/skills/diagnose-and-fix/SKILL.md': _validFile,
      };
      final skills = await loadBuiltInAgentSkillsFromAssets(
        readAsset: (path) async => files[path]!,
        listSkillAssets: () async => files.keys.toList(),
      );
      expect(skills.map((s) => s.id), [
        'agent_skill_diagnose-and-fix',
        'agent_skill_research-and-answer',
      ]);
      expect(skills.first.sortOrder, 0);
      expect(skills.last.sortOrder, 1);
    });

    test('falls back to the hardcoded slug list when the manifest is empty',
        () async {
      final skills = await loadBuiltInAgentSkillsFromAssets(
        readAsset: (path) async {
          if (path.endsWith('diagnose-and-fix/SKILL.md')) return _validFile;
          throw Exception('no such asset: $path');
        },
        listSkillAssets: () async => const [],
      );
      // Five files fail to load and are skipped with a warning; the
      // one good file still loads.
      expect(skills.map((s) => s.id), ['agent_skill_diagnose-and-fix']);
    });

    test('a bad file is skipped, the rest still load', () async {
      final skills = await loadBuiltInAgentSkillsFromAssets(
        readAsset: (path) async {
          if (path.contains('diagnose-and-fix')) return _validFile;
          return '---\nname: Bad\ncategory: nope\n---\n\nBody.\n';
        },
        listSkillAssets: () async => [
          'assets/skills/diagnose-and-fix/SKILL.md',
          'assets/skills/research-and-answer/SKILL.md',
        ],
      );
      expect(skills.map((s) => s.id), ['agent_skill_diagnose-and-fix']);
    });

    test('slug comes from the asset path', () {
      expect(skillSlugFromAssetPath('assets/skills/diagnose-and-fix/SKILL.md'),
          'diagnose-and-fix');
    });
  });

  group('built-in files on disk', () {
    test('all six bundled SKILL.md files parse and name only real tools',
        () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      for (final slug in AgentSkill.builtInSlugs) {
        final path = 'assets/skills/$slug/SKILL.md';
        // The real bundle, read through rootBundle: the same path
        // the app loads at startup.
        final content = await rootBundle.loadString(path);
        final skill = parseSkillFile(slug, content);
        expect(skill.id, 'agent_skill_$slug');
        expect(skill.instructions.split('\n').length, greaterThanOrEqualTo(15),
            reason: '$slug instructions are too short to be real');
        // Part C: executable steps (exact calls, embedded scripts)
        // may grow past Part B's 40-line budget, but stay tight.
        expect(skill.instructions.split('\n').length, lessThanOrEqualTo(60),
            reason: '$slug instructions exceed the 60-line budget');
        for (final tool in skill.allowedTools) {
          expect(ToolRegistry.byName(tool), isNotNull,
              reason: '$slug names $tool, which is not a registry tool');
        }
      }
    });

    test('the six task skills cover six of the seven categories', () {
      // Six task-based built-ins across the seven categories: cli
      // takes diagnose-and-fix, browser research-and-answer, phone
      // phone-task, planning plan-and-execute, media create-image,
      // memory remember-and-recall; files has no task skill yet.
      final categories = <String>{};
      for (final slug in AgentSkill.builtInSlugs) {
        final content = File('assets/skills/$slug/SKILL.md').readAsStringSync();
        final skill = parseSkillFile(slug, content);
        categories.add(skill.category.name);
      }
      expect(categories,
          {'cli', 'browser', 'phone', 'planning', 'media', 'memory'});
    });

    test('all six built-ins declare their guestTools honestly', () {
      // Part C: the programs each skill's executable steps invoke
      // in the Ubuntu guest. Phone, image and memory run through
      // app tools / chat only, so they declare none.
      const expected = <String, List<String>>{
        'diagnose-and-fix': ['python3', 'curl', 'jq'],
        'research-and-answer': ['curl', 'python3'],
        'phone-task': [],
        'plan-and-execute': ['python3'],
        'create-image': [],
        'remember-and-recall': [],
      };
      for (final slug in AgentSkill.builtInSlugs) {
        final content = File('assets/skills/$slug/SKILL.md').readAsStringSync();
        final skill = parseSkillFile(slug, content);
        expect(skill.guestTools, expected[slug], reason: slug);
        // Every declared guest program is actually invoked in the
        // instructions — a declaration without a use is words.
        for (final program in skill.guestTools) {
          expect(skill.instructions, contains(program),
              reason: '$slug declares $program but never runs it');
        }
      }
    });

    test('every built-in carries executable content, not vague advice',
        () {
      // Marker: a backticked exact invocation — a JSON tool call
      // with parameters for the five tool-driven skills, and the
      // exact generator settings for create-image (a chat feature
      // with no tool to call). Vague advice ("consider checking")
      // contains neither and would fail this.
      final marker = RegExp(r'`(\{"tool":"[a-zA-Z]+"|steps=15, size=384)');
      for (final slug in AgentSkill.builtInSlugs) {
        final content = File('assets/skills/$slug/SKILL.md').readAsStringSync();
        final skill = parseSkillFile(slug, content);
        expect(marker.hasMatch(skill.instructions), isTrue,
            reason: '$slug has no exact executable step');
      }
    });
  });
}
