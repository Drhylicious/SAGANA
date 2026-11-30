import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sagana/data/models/farmer_profile_model.dart';
import 'package:sagana/data/services/membership_document_service.dart';

void main() {
  group('Farmer 5-step application models & documents', () {
    test('MembershipDocumentPick detects images vs documents', () {
      final img = MembershipDocumentPick(
        fileName: 'id.jpg',
        extension: 'JPG',
        bytes: Uint8List.fromList([1, 2, 3]),
      );
      final pdf = MembershipDocumentPick(
        fileName: 'residency.pdf',
        extension: 'pdf',
        bytes: Uint8List.fromList([1, 2, 3]),
      );
      final empty = MembershipDocumentPick(
        fileName: 'empty.pdf',
        extension: 'pdf',
        bytes: Uint8List(0),
      );
      final remote = const MembershipDocumentPick(
        fileName: 'farming.docx',
        extension: 'docx',
        uploadedUrl: 'https://example.com/farming.docx',
      );

      expect(img.isImage, isTrue);
      expect(img.hasFile, isTrue);
      expect(pdf.isImage, isFalse);
      expect(pdf.hasFile, isTrue);
      expect(empty.hasFile, isFalse);
      expect(remote.isImage, isFalse);
      expect(remote.hasFile, isTrue);
    });

    test('FarmerProfileModel.fromMap parses documents and agreement timestamps', () {
      final model = FarmerProfileModel.fromMap({
        'user_id': 'u-1',
        'full_name': 'Juan Dela Cruz',
        'farm_name': 'Dela Cruz Farm',
        'farm_street': 'Rizal St.',
        'farm_house_no': '12',
        'land_area_hectares': 2.5,
        'years_farming': 8,
        'farm_ownership_type': 'Owned',
        'primary_crops': ['Avocado', 'Tomato'],
        'proof_of_residency_url': 'https://example.com/residency.pdf',
        'proof_of_residency_name': 'residency.pdf',
        'proof_of_farming_url': 'https://example.com/farming.jpg',
        'proof_of_farming_name': 'farming.jpg',
        'valid_id_url': 'https://example.com/id.png',
        'valid_id_name': 'id.png',
        'bylaws_agreed_at': '2026-11-27T08:00:00Z',
        'orientation_agreed_at': '2026-11-27T08:00:00Z',
      });

      expect(model.farmName, 'Dela Cruz Farm');
      expect(model.farmOwnershipType, 'Owned');
      expect(model.primaryCrops, ['Avocado', 'Tomato']);
      expect(model.proofOfResidencyUrl, 'https://example.com/residency.pdf');
      expect(model.proofOfResidencyName, 'residency.pdf');
      expect(model.proofOfFarmingUrl, 'https://example.com/farming.jpg');
      expect(model.proofOfFarmingName, 'farming.jpg');
      expect(model.validIdUrl, 'https://example.com/id.png');
      expect(model.validIdName, 'id.png');
      expect(model.bylawsAgreedAt, isNotNull);
      expect(model.orientationAgreedAt, isNotNull);
    });

    test('EN and TL localizations have all 5-step application keys', () {
      final en =
          jsonDecode(File('lib/core/l10n/app_en.arb').readAsStringSync())
              as Map<String, dynamic>;
      final tl =
          jsonDecode(File('lib/core/l10n/app_tl.arb').readAsStringSync())
              as Map<String, dynamic>;
      final keys = en.keys
          .where((k) => !k.startsWith('@') && (k.startsWith('appStep') ||
              k.startsWith('appFarm') ||
              k.startsWith('appPrimary') ||
              k.startsWith('appDoc') ||
              k.startsWith('docUpload') ||
              k.startsWith('appAgree') ||
              k.startsWith('appCapital') ||
              k.startsWith('appSummary') ||
              k.startsWith('appEditApplication') ||
              k.startsWith('appOfficerPending') ||
              k.startsWith('appManagerAutoApprove')))
          .toList();

      expect(keys.length, greaterThanOrEqualTo(35));
      for (final k in keys) {
        expect(tl.containsKey(k), isTrue, reason: 'Missing TL key: $k');
        expect((tl[k] as String).trim(), isNotEmpty, reason: 'Empty TL key: $k');
      }
    });
  });
}
