import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/l10n/app_localizations.dart';
import '../../presentation/widgets/app_toast.dart';

/// A locally picked or already-uploaded membership document.
class MembershipDocumentPick {
  final String fileName;
  final String extension;
  final Uint8List? bytes;
  final String? uploadedUrl;

  const MembershipDocumentPick({
    required this.fileName,
    required this.extension,
    this.bytes,
    this.uploadedUrl,
  });

  bool get isImage {
    final ext = extension.toLowerCase();
    return ext == 'jpg' || ext == 'jpeg' || ext == 'png' || ext == 'webp';
  }

  bool get hasFile =>
      (bytes != null && bytes!.isNotEmpty) ||
      (uploadedUrl != null && uploadedUrl!.trim().isNotEmpty);

  Map<String, dynamic> toMap() => {
    'fileName': fileName,
    'extension': extension,
    if (bytes != null) 'bytes': bytes,
    if (uploadedUrl != null) 'uploadedUrl': uploadedUrl,
  };

  factory MembershipDocumentPick.fromMap(Map<dynamic, dynamic> map) =>
      MembershipDocumentPick(
        fileName: map['fileName'] as String? ?? 'document',
        extension: map['extension'] as String? ?? 'pdf',
        bytes: map['bytes'] as Uint8List?,
        uploadedUrl: map['uploadedUrl'] as String?,
      );
}

class MembershipDocumentService {
  MembershipDocumentService._();

  static const int maxBytes = 10 * 1024 * 1024; // 10 MB

  @visibleForTesting
  static Future<MembershipDocumentPick?> Function(AppLocalizations l10n)?
  debugPickOverride;

  @visibleForTesting
  static Future<String> Function(String folder, String docKey, MembershipDocumentPick doc)?
  debugUploadOverride;

  static const List<String> allowedExtensions = [
    'pdf',
    'doc',
    'docx',
    'jpg',
    'jpeg',
    'png',
    'webp',
  ];

  static String _contentType(String ext) {
    switch (ext.toLowerCase()) {
      case 'pdf':
        return 'application/pdf';
      case 'doc':
        return 'application/msword';
      case 'docx':
        return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
      case 'png':
        return 'image/png';
      case 'webp':
        return 'image/webp';
      default:
        return 'image/jpeg';
    }
  }

  /// Lets the user choose a PDF, Word (.doc/.docx), or image file up to 10 MB.
  /// Returns null when cancelled; throws a readable message if too large or invalid.
  static Future<MembershipDocumentPick?> pickDocument(
    AppLocalizations l10n,
  ) async {
    if (debugPickOverride != null) return debugPickOverride!(l10n);
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: allowedExtensions,
      withData: true,
    );
    if (result == null || result.files.isEmpty) return null;
    final file = result.files.first;
    final bytes = file.bytes;
    if (bytes == null || bytes.isEmpty) {
      throw Exception(l10n.docUploadReadFailed);
    }
    if (bytes.lengthInBytes > maxBytes) {
      throw Exception(l10n.docUploadTooLarge);
    }
    final ext = (file.extension ?? file.name.split('.').last).toLowerCase();
    if (!allowedExtensions.contains(ext)) {
      throw Exception(l10n.docUploadUnsupportedType);
    }
    return MembershipDocumentPick(
      fileName: file.name,
      extension: ext,
      bytes: bytes,
    );
  }

  static const String _bucketName = 'membership_documents';
  static const int _signedUrlSeconds = 3600;

  /// Extracts the storage object path from a stored public/signed URL or
  /// returns the path as-is when already relative.
  static String? extractStoragePath(String? urlOrPath) {
    if (urlOrPath == null) return null;
    final trimmed = urlOrPath.trim();
    if (trimmed.isEmpty) return null;
    final withoutQuery = trimmed.split('?').first;
    const markers = [
      '/storage/v1/object/public/$_bucketName/',
      '/storage/v1/object/sign/$_bucketName/',
      '/storage/v1/object/authenticated/$_bucketName/',
    ];
    for (final marker in markers) {
      final idx = withoutQuery.indexOf(marker);
      if (idx >= 0) {
        return Uri.decodeComponent(withoutQuery.substring(idx + marker.length));
      }
    }
    if (!withoutQuery.startsWith('http://') && !withoutQuery.startsWith('https://')) {
      return withoutQuery;
    }
    return null;
  }

  /// Resolves a short-lived signed URL for private `membership_documents`
  /// objects so applicants and authorized staff can view them safely.
  static Future<String?> resolvePreviewUrl(String? urlOrPath) async {
    if (urlOrPath == null || urlOrPath.trim().isEmpty) return null;
    final storagePath = extractStoragePath(urlOrPath);
    if (storagePath == null) return urlOrPath;
    try {
      return await Supabase.instance.client.storage
          .from(_bucketName)
          .createSignedUrl(storagePath, _signedUrlSeconds);
    } catch (_) {
      return urlOrPath.startsWith('http') ? urlOrPath : null;
    }
  }

  /// Uploads [doc] to `membership_documents/<folder>/<docKey>_<ts>.<ext>` and
  /// returns its storage path (or existing URL/path when unchanged).
  static Future<String> uploadDocument({
    required SupabaseClient client,
    required String folder,
    required String docKey,
    required MembershipDocumentPick doc,
  }) async {
    if (debugUploadOverride != null) {
      return debugUploadOverride!(folder, docKey, doc);
    }
    if (doc.bytes == null || doc.bytes!.isEmpty) {
      if (doc.uploadedUrl != null && doc.uploadedUrl!.isNotEmpty) {
        return doc.uploadedUrl!;
      }
      throw Exception('Missing document bytes for $docKey');
    }
    final ext = doc.extension.toLowerCase();
    final path =
        '$folder/${docKey}_${DateTime.now().millisecondsSinceEpoch}.$ext';
    await client.storage.from(_bucketName).uploadBinary(
          path,
          doc.bytes!,
          fileOptions: FileOptions(
            contentType: _contentType(ext),
            upsert: true,
          ),
        );
    return path;
  }

  /// Opens a full-screen preview for images (local bytes or remote URL) or
  /// launches PDF/Word files in the device's viewer / browser.
  static Future<void> openPreview(
    BuildContext context, {
    required String title,
    Uint8List? bytes,
    String? url,
    String? fileName,
  }) async {
    final ext = (fileName ?? url ?? '')
        .split('?')
        .first
        .split('.')
        .last
        .toLowerCase();
    final isImg =
        ext == 'jpg' || ext == 'jpeg' || ext == 'png' || ext == 'webp';

    final resolvedUrl = (bytes == null || bytes.isEmpty)
        ? await resolvePreviewUrl(url)
        : url;
    if (!context.mounted) return;

    if (isImg && ((bytes != null && bytes.isNotEmpty) || (resolvedUrl != null && resolvedUrl.isNotEmpty))) {
      await showDialog<void>(
        context: context,
        barrierColor: Colors.black87,
        builder: (ctx) => Dialog.fullscreen(
          backgroundColor: Colors.black,
          child: Stack(
            children: [
              Center(
                child: InteractiveViewer(
                  minScale: 0.8,
                  maxScale: 4.0,
                  child: bytes != null && bytes.isNotEmpty
                      ? Image.memory(bytes, fit: BoxFit.contain)
                      : Image.network(
                          resolvedUrl!,
                          fit: BoxFit.contain,
                          errorBuilder: (_, __, ___) => const Icon(
                            Icons.broken_image_outlined,
                            color: Colors.white54,
                            size: 64,
                          ),
                        ),
                ),
              ),
              Positioned(
                top: MediaQuery.paddingOf(ctx).top + 8,
                left: 16,
                right: 16,
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.poppins(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, color: Colors.white),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
      return;
    }

    if (resolvedUrl != null && resolvedUrl.isNotEmpty) {
      final uri = Uri.tryParse(resolvedUrl);
      if (uri != null && await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
        return;
      }
    }

    if (!context.mounted) return;
    AppToast.show(context, fileName ?? title);
  }
}
