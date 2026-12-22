import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:kinnee/repository/repository.dart';

/// Экран домена: сам домен (реактивный AppBar - обновляется и при
/// переименовании изнутри) и участники. Подписки на профили - зеркало
/// TaskListBloc (state/task_list/task_list.dart): чужая User-модель
/// приватна и не читается, имя участника приходит маскированной копией
/// [MemberProfile] (экспонирование, docs/ai/01-architecture.md).
class DomainContentBloc extends Bloc<DomainContentEvent, DomainContentState> {
  DomainContentBloc({
    required Repository repository,
    required String domainId,
  })  : _repo = repository,
        _domainId = domainId,
        super(const DomainContentState()) {
    on<DomainContentInitRequested>(_onInit);
    on<DomainRenamed>(_onRenamed);
    _subscriberId = repository.addSyncListener(_onRemoteChange, (_, __) {});
  }

  final Repository _repo;
  final String _domainId;
  late final int _subscriberId;

  @override
  Future<void> close() {
    _repo.removeSyncListener(_subscriberId);
    return super.close();
  }

  void _onRemoteChange(String id, dynamic value) {
    if (value is Domain || value is MemberProfile) {
      add(const DomainContentInitRequested());
    }
  }

  Future<void> _onInit(
    DomainContentInitRequested event,
    Emitter<DomainContentState> emit,
  ) async {
    final domain = _repo.getModel<Domain>(_domainId, _subscriberId);
    if (domain == null) return;
    final selfId = _repo.myId;
    final members = <DomainMemberView>[];
    for (final pid in domain.participantsIds) {
      if (pid.isEmpty) continue;
      // Чужая User-модель не читается: подписываем на синк ПРОФИЛЬ-копию
      // (детерминированный id). Без подписки с subscriberId getModel
      // молча не подписывается - профиль никогда не попадёт в локальное
      // хранилище (см. комментарий в TaskListBloc._subscribeDomainParticipants).
      if (pid != selfId) {
        _repo.getModel<MemberProfile>(
            Exposition.profileId(pid, _domainId), _subscriberId);
      }
      final card = Exposition.profileCard(_repo, _domainId, pid, _subscriberId);
      members.add(DomainMemberView(
        userId: pid,
        isSelf: pid == selfId,
        // null - профиль ещё не приехал: в UI плейсхолдер.
        name: card?.name,
      ));
    }
    emit(DomainContentState(domain: domain, members: members));
  }

  Future<void> _onRenamed(
    DomainRenamed event,
    Emitter<DomainContentState> emit,
  ) async {
    final domain = state.domain;
    final title = event.title.trim();
    if (domain == null || title.isEmpty) return;
    // Новый экземпляр (copyWith переносит связи), не правка экземпляра
    // из хранилища - он может уже стоять в очереди синка. Локальное
    // сохранение sync-слушатель не будит - обновляем стейт явно.
    final changed = domain.copyWith(title: title);
    await _repo.saveModel(changed, _subscriberId);
    emit(state.copyWith(domain: () => changed));
  }
}

/// Строка списка участников для UI: уже обезличенные данные карточек,
/// без чтения чужих User-моделей.
class DomainMemberView extends Equatable {
  const DomainMemberView({
    required this.userId,
    required this.isSelf,
    this.name,
  });

  final String userId;
  final bool isSelf;

  /// Имя из карточки профиля; null - профиль ещё не приехал (плейсхолдер).
  final String? name;

  @override
  List<Object?> get props => [userId, isSelf, name];
}

class DomainContentState extends Equatable {
  const DomainContentState({
    this.domain,
    this.members = const [],
  });
  final Domain? domain;
  final List<DomainMemberView> members;

  DomainContentState copyWith({
    Domain? Function()? domain,
    List<DomainMemberView> Function()? members,
  }) {
    return DomainContentState(
      domain: domain != null ? domain() : this.domain,
      members: members != null ? members() : this.members,
    );
  }

  @override
  List<Object?> get props => [domain, members];
}

sealed class DomainContentEvent extends Equatable {
  const DomainContentEvent();

  @override
  List<Object> get props => [];
}

final class DomainContentInitRequested extends DomainContentEvent {
  const DomainContentInitRequested();
}

/// Переименование из меню AppBar домена: сохранение обычным путём -
/// доезжает до партнёра через синк.
final class DomainRenamed extends DomainContentEvent {
  const DomainRenamed(this.title);
  final String title;
}
