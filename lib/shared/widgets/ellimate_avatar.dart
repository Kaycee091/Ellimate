import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../app/theme/app_colors.dart';

/// Opens a person's profile: your own goes to the Profile tab, a roommate's
/// to the roommate profile (which applies their privacy settings and the
/// apartment boundary on the server). The one place that decides this.
void openProfile(BuildContext context, String userId) {
  final me = Supabase.instance.client.auth.currentUser?.id;
  if (userId == me) {
    context.go('/profile');
  } else {
    context.push('/roommates/$userId');
  }
}

class ElliMateAvatar extends StatelessWidget {
  const ElliMateAvatar({
    super.key,
    this.imageUrl,
    required this.name,
    this.radius = 20,
    this.fontSize,
    this.userId,
  });

  /// When set, tapping the avatar opens this person's profile.
  final String? userId;

  final String? imageUrl;
  final String name;
  final double radius;
  final double? fontSize;

  String get _initials {
    final parts = name.trim().split(' ');
    if (parts.length >= 2) {
      return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
    }
    return name.isNotEmpty ? name[0].toUpperCase() : '?';
  }

  Color get _backgroundColor {
    final colors = [
      AppColors.primaryCoral,
      AppColors.blue,
      AppColors.purple,
      AppColors.success,
      AppColors.warning,
    ];
    final index = name.codeUnits.fold(0, (a, b) => a + b) % colors.length;
    return colors[index];
  }

  @override
  Widget build(BuildContext context) {
    final avatar = _avatar();
    if (userId == null) return avatar;
    return Semantics(
      button: true,
      label: 'Open profile of $name',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => openProfile(context, userId!),
        child: avatar,
      ),
    );
  }

  Widget _avatar() {
    if (imageUrl != null && imageUrl!.isNotEmpty) {
      return CircleAvatar(
        radius: radius,
        backgroundColor: _backgroundColor,
        child: ClipOval(
          child: CachedNetworkImage(
            imageUrl: imageUrl!,
            width: radius * 2,
            height: radius * 2,
            fit: BoxFit.cover,
            placeholder: (context, url) => _initalsWidget(),
            errorWidget: (context, url, error) => _initalsWidget(),
          ),
        ),
      );
    }

    return CircleAvatar(
      radius: radius,
      backgroundColor: _backgroundColor,
      child: _initalsWidget(),
    );
  }

  Widget _initalsWidget() {
    return Text(
      _initials,
      style: TextStyle(
        color: AppColors.white,
        fontSize: fontSize ?? radius * 0.65,
        fontWeight: FontWeight.w700,
      ),
    );
  }
}
