/// Loads the built-in agent skills from the bundled SKILL.md files.
///
/// Discovery mechanism: the Flutter asset manifest. The loader reads
/// `AssetManifest.json` from the root bundle, takes every key under
/// `assets/skills/` ending in `/SKILL.md`, and parses each file —
/// so adding `assets/skills/<slug>/SKILL.md` adds a skill with no
/// code change. When the manifest cannot be read (older tooling, a
/// test without an asset bundle), it falls back to the hardcoded
/// slug list in [AgentSkill.builtInSlugs] and loads each file by
/// path — the same files, the same parse, only the discovery differs.
/// A file that fails to parse is skipped with a printed warning, so
/// one bad file never blocks the other five; the failure is still
/// visible in the log.
///
/// The loader takes injectable readers so tests can pass fake asset
/// text without a bundle: [loadBuiltInAgentSkillsFromAssets] accepts an
/// optional [readAsset] (defaults to `rootBundle.loadString`) and an
/// optional [listSkillAssets] (defaults to the manifest scan).
library;

import 'dart:convert';

import 'package:flutter/services.dart';

import '../models/agent_skill.dart';
import 'skill_file_parser.dart';

/// The bundled SKILL.md asset paths, from the asset manifest.
/// Returns [] when the manifest cannot be read.
Future<List<String>> listSkillAssetPaths({
  Future<String> Function(String path)? readAsset,
}) async {
  final read = readAsset ?? rootBundle.loadString;
  try {
    final manifestJson = await read('AssetManifest.json');
    final manifest = jsonDecode(manifestJson) as Map<String, dynamic>;
    final paths = manifest.keys
        .where((k) =>
            k.startsWith('assets/skills/') && k.endsWith('/SKILL.md'))
        .toList()
      ..sort();
    return paths;
  } catch (_) {
    return const [];
  }
}

/// Slug from an asset path: `assets/skills/diagnose-and-fix/SKILL.md`
/// → `diagnose-and-fix`.
String skillSlugFromAssetPath(String path) {
  final parts = path.split('/');
  if (parts.length >= 3) return parts[parts.length - 2];
  return path;
}

/// Loads every built-in skill: discover the SKILL.md files, parse
/// each, sort by catalog order (the [AgentSkill.builtInSlugs] order)
/// then by slug. Never throws: a discovery failure falls back to
/// the hardcoded slug list, and a single unparsable file is skipped
/// with a warning.
Future<List<AgentSkill>> loadBuiltInAgentSkillsFromAssets({
  Future<String> Function(String path)? readAsset,
  Future<List<String>> Function()? listSkillAssets,
}) async {
  final read = readAsset ?? rootBundle.loadString;
  var paths = await (listSkillAssets != null
      ? listSkillAssets()
      : listSkillAssetPaths(readAsset: read));
  if (paths.isEmpty) {
    // Manifest unavailable: the hardcoded slug list is the fallback
    // discovery — same files, same parse.
    paths = [
      for (final slug in AgentSkill.builtInSlugs)
        'assets/skills/$slug/SKILL.md',
    ];
  }
  final catalogOrder = {
    for (var i = 0; i < AgentSkill.builtInSlugs.length; i++)
      AgentSkill.builtInSlugs[i]: i,
  };
  final skills = <AgentSkill>[];
  for (final path in paths) {
    final slug = skillSlugFromAssetPath(path);
    try {
      final content = await read(path);
      skills.add(parseSkillFile(
        slug,
        content,
        sortOrder: catalogOrder[slug] ?? skills.length,
      ));
    } catch (e) {
      // One bad file must not block the rest — but it must be visible.
      // ignore: avoid_print
      print('[SkillLoader] skipping $path: $e');
    }
  }
  skills.sort((a, b) {
    final order = a.sortOrder.compareTo(b.sortOrder);
    return order != 0 ? order : a.name.compareTo(b.name);
  });
  return skills;
}
