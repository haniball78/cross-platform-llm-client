/// Guest path rules for the Linux guest tools.
///
/// Relative paths live under the agent workspace /home/agent.
/// /phone, /sdcard and /shared are the bind-mounted host folders
/// (app files, external files, /sdcard/PrivateLM). Writes are only
/// allowed under those four roots; reads and listings may use any
/// guest path that does not escape the guest.
class GuestPaths {
  static const agentHome = '/home/agent';

  static const _writeRoots = ['/home/agent', '/phone', '/sdcard', '/shared'];

  /// Normalizes a guest path, or '' when it escapes the guest.
  static String normalize(String path) {
    var absolute = path.trim();
    if (absolute.isEmpty) return agentHome;
    if (!absolute.startsWith('/')) absolute = '$agentHome/$absolute';
    final segments = <String>[];
    for (final part in absolute.split('/')) {
      switch (part) {
        case '' || '.':
          break;
        case '..':
          if (segments.isEmpty) return '';
          segments.removeLast();
        default:
          segments.add(part);
      }
    }
    return '/${segments.join('/')}';
  }

  static bool isValid(String path) => normalize(path).isNotEmpty;

  static bool isWriteAllowed(String path) {
    final normalized = normalize(path);
    if (normalized.isEmpty) return false;
    return _writeRoots.any(
      (root) => normalized == root || normalized.startsWith('$root/'),
    );
  }
}
