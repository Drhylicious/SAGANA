import 'dart:typed_data';

import '../repositories/add_member_repository.dart';
import '../repositories/admin_profile_repository.dart';
import 'admin_profile_state_service.dart';
import 'auth_service.dart';
import 'membership_document_service.dart';
import '../repositories/buyer_address_repository.dart';
import '../repositories/buyer_profile_repository.dart';
import '../repositories/capital_contribution_repository.dart';
import '../repositories/crop_repository.dart';
import '../repositories/farmer_profile_repository.dart';
import '../repositories/notification_repository.dart';
import '../../core/utils/person_name.dart';
import 'offline_actions.dart';
import 'profile_state_service.dart';

/// Sends one queued action to the server. Called only by SyncService.
///
/// Each handler runs the same `...Online` write the screen would have run, so
/// a queued action and an online action can never drift apart. A rejection
/// (a PostgrestException, or a validation error thrown by the write) leaves
/// the action queued with its reason. See SyncService.
class OfflineActionReplay {
  OfflineActionReplay._();

  static Future<void> run(String kind, Map<dynamic, dynamic> p) async {
    switch (kind) {
      case 'farmer_basic_info':
        await FarmerProfileRepository().updateBasicInfoOnline(
          name: NameParts.fromRow(p['name'] as Map?),
          fullName: p['fullName'] as String?,
          phoneNumber: p['phoneNumber'] as String?,
          contactEmail: p['contactEmail'] as String?,
          dateOfBirth: decodeDate(p['dateOfBirth']),
          gender: p['gender'] as String?,
          clearDateOfBirth: p['clearDateOfBirth'] as bool? ?? false,
          clearGender: p['clearGender'] as bool? ?? false,
        );
        await FarmerProfileStateService.instance.refresh();
      case 'farmer_farm_details':
        await FarmerProfileRepository().updateFarmDetailsOnline(
          farmName: p['farmName'] as String?,
          farmAddress: p['farmAddress'] as String?,
          farmStreet: p['farmStreet'] as String?,
          farmBuilding: p['farmBuilding'] as String?,
          farmHouseNo: p['farmHouseNo'] as String?,
          landAreaHectares: (p['landAreaHectares'] as num?)?.toDouble(),
          yearsFarming: p['yearsFarming'] as int?,
          farmLatitude: (p['farmLatitude'] as num?)?.toDouble(),
          farmLongitude: (p['farmLongitude'] as num?)?.toDouble(),
          farmOwnershipType: p['farmOwnershipType'] as String?,
          soilType: p['soilType'] as String?,
          waterSource: p['waterSource'] as String?,
          clearLandArea: p['clearLandArea'] as bool? ?? false,
          clearYearsFarming: p['clearYearsFarming'] as bool? ?? false,
          clearOwnershipType: p['clearOwnershipType'] as bool? ?? false,
        );
        await FarmerProfileStateService.instance.refresh();
      case 'farmer_photo':
        await FarmerProfileRepository().updatePhotoOnline(
          imageBytes: p['imageBytes'] as Uint8List,
          fileExtension: p['fileExtension'] as String,
        );
        await FarmerProfileStateService.instance.refresh();
      case 'farmer_resubmit_application':
        await AuthService.updatePendingFarmerApplicationOnline(
          farmName: p['farmName'] as String,
          street: p['street'] as String,
          building: p['building'] as String?,
          houseNo: p['houseNo'] as String,
          landAreaHectares: (p['landAreaHectares'] as num).toDouble(),
          yearsFarming: p['yearsFarming'] as int,
          farmOwnershipType: p['farmOwnershipType'] as String,
          primaryCrops: (p['primaryCrops'] as List?)?.cast<String>() ?? const [],
          residencyDoc: p['residencyDoc'] != null
              ? MembershipDocumentPick.fromMap(p['residencyDoc'] as Map)
              : null,
          farmingDoc: p['farmingDoc'] != null
              ? MembershipDocumentPick.fromMap(p['farmingDoc'] as Map)
              : null,
          validIdDoc: p['validIdDoc'] != null
              ? MembershipDocumentPick.fromMap(p['validIdDoc'] as Map)
              : null,
          bylawsAgreed: p['bylawsAgreed'] as bool? ?? true,
          orientationAgreed: p['orientationAgreed'] as bool? ?? true,
        );
        await FarmerProfileStateService.instance.refresh();
      case 'admin_create_farmer':
        final res = await AddMemberRepository().createMember(
          username: p['username'] as String,
          password: p['password'] as String,
          surname: p['surname'] as String,
          firstName: p['firstName'] as String,
          middleInitial: p['middleInitial'] as String?,
          suffix: p['suffix'] as String?,
          phoneNumber: p['phoneNumber'] as String?,
          contactEmail: p['contactEmail'] as String?,
          dateOfBirth: decodeDate(p['dateOfBirth']),
          gender: p['gender'] as String?,
          farmName: p['farmName'] as String,
          street: p['street'] as String,
          building: p['building'] as String?,
          houseNo: p['houseNo'] as String,
          landAreaHectares: (p['landAreaHectares'] as num).toDouble(),
          yearsFarming: p['yearsFarming'] as int,
          farmOwnershipType: p['farmOwnershipType'] as String,
          primaryCrops: (p['primaryCrops'] as List?)?.cast<String>() ?? const [],
          residencyDoc: p['residencyDoc'] != null
              ? MembershipDocumentPick.fromMap(p['residencyDoc'] as Map)
              : null,
          farmingDoc: p['farmingDoc'] != null
              ? MembershipDocumentPick.fromMap(p['farmingDoc'] as Map)
              : null,
          validIdDoc: p['validIdDoc'] != null
              ? MembershipDocumentPick.fromMap(p['validIdDoc'] as Map)
              : null,
          bylawsAgreed: p['bylawsAgreed'] as bool? ?? true,
          orientationAgreed: p['orientationAgreed'] as bool? ?? true,
        );
        if (!res.isSuccess) {
          throw Exception(res.message ?? 'Could not create farmer account.');
        }
      case 'buyer_profile':
        await BuyerProfileRepository().updateProfileOnline(
          name: NameParts.fromRow(p['name'] as Map?),
          fullName: p['fullName'] as String?,
          phoneNumber: p['phoneNumber'] as String?,
          photoUrl: p['photoUrl'] as String?,
          contactEmail: p['contactEmail'] as String?,
          dateOfBirth: decodeDate(p['dateOfBirth']),
          gender: p['gender'] as String?,
        );
      case 'admin_basic_info':
        await AdminProfileRepository().updateBasicInfoOnline(
          name: NameParts.fromRow(p['name'] as Map?),
          fullName: p['fullName'] as String?,
          phoneNumber: p['phoneNumber'] as String?,
          dateOfBirth: decodeDate(p['dateOfBirth']),
          gender: p['gender'] as String?,
        );
        await AdminProfileStateService.instance.refresh();
      case 'admin_photo':
        await AdminProfileRepository().updatePhotoOnline(
          imageBytes: p['imageBytes'] as Uint8List,
          fileExtension: p['fileExtension'] as String,
        );
        await AdminProfileStateService.instance.refresh();
      case 'admin_photo_remove':
        await AdminProfileRepository().removePhotoOnline();
        await AdminProfileStateService.instance.refresh();
      case 'address_add':
        await BuyerAddressRepository().addAddressOnline(
          id: p['id'] as String,
          label: p['label'] as String,
          recipientName: p['recipientName'] as String?,
          contactNumber: p['contactNumber'] as String?,
          addressLine: p['addressLine'] as String,
          latitude: (p['latitude'] as num?)?.toDouble(),
          longitude: (p['longitude'] as num?)?.toDouble(),
          notes: p['notes'] as String?,
          isDefault: p['isDefault'] as bool? ?? false,
          structureColumns: _columns(p['structureColumns']),
        );
      case 'address_update':
        await BuyerAddressRepository().updateAddressOnline(
          id: p['id'] as String,
          label: p['label'] as String,
          recipientName: p['recipientName'] as String?,
          contactNumber: p['contactNumber'] as String?,
          addressLine: p['addressLine'] as String,
          latitude: (p['latitude'] as num?)?.toDouble(),
          longitude: (p['longitude'] as num?)?.toDouble(),
          notes: p['notes'] as String?,
          structureColumns: _columns(p['structureColumns']),
        );
      case 'address_delete':
        await BuyerAddressRepository().deleteAddressOnline(p['id'] as String);
      case 'address_default':
        await BuyerAddressRepository().setDefaultAddressOnline(
          p['id'] as String,
          logActivity: p['logActivity'] as bool? ?? true,
        );
      case 'crop_photo':
        await CropRepository().setCropPhotoOnline(
          bytes: p['bytes'] as Uint8List,
          fileExtension: p['fileExtension'] as String,
          cropId: p['cropId'] as String,
          cropName: p['cropName'] as String,
        );
      case 'crop_add':
        await CropRepository().addCropOnline(
          id: p['id'] as String,
          cropName: p['cropName'] as String,
          category: p['category'] as String,
          cropMasterId: p['cropMasterId'] as String,
        );
      case 'crop_request':
        await CropRepository().requestNewCropOnline(
          id: p['id'] as String,
          cropName: p['cropName'] as String,
          category: p['category'] as String,
          cropType: p['cropType'] as String?,
          shelfLifeDays: (p['shelfLifeDays'] as num?)?.toInt(),
        );
      case 'notification_read':
        await NotificationRepository().markAsReadOnline(p['id'] as String);
      case 'notification_read_all':
        await NotificationRepository().markAllAsReadOnline();
      case 'notification_unread':
        await NotificationRepository().markAsUnreadOnline(p['id'] as String);
      case 'notification_unread_all':
        await NotificationRepository().markAllAsUnreadOnline();
      case 'notification_delete':
        await NotificationRepository().deleteNotificationOnline(
          p['id'] as String,
        );
      case 'notification_delete_all':
        await NotificationRepository().deleteAllNotificationsOnline();
      case 'capital_record':
        await CapitalContributionRepository().recordContributionOnline(
          eventId: p['eventId'] as String,
          farmerId: p['farmerId'] as String,
          amount: (p['amount'] as num).toDouble(),
          source: p['source'] as String,
          note: p['note'] as String?,
          effectiveDate: p['effectiveDate'] == null
              ? null
              : DateTime.parse(p['effectiveDate'] as String),
        );
      default:
        throw StateError('Unknown queued action: $kind');
    }
  }

  static Map<String, dynamic>? _columns(Object? value) =>
      value == null ? null : Map<String, dynamic>.from(value as Map);
}
