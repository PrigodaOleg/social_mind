import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:equatable/equatable.dart';


class DomainListBloc extends Bloc<DomainListEvent, DomainListState> {
  // Domain can be:
  // created
  // deleted
  DomainListBloc({
    required Repository repository
    }) : _repo = repository,
     super(const DomainListState()) {
    on<DomainListStateInitRequested>(_onStateInit);
    on<DomainCreationRequested>(_onCreation);
    on<DomainDeletionRequested>(_onDeletion);
    on<DomainChangingRequested>(_onChanging);
    on<DomainSyncRequested>(_onSync);
  }

  final Repository _repo;
  late final int listenerId;
  
  @override
  Future<void> close() {
    //cancel streams
    _repo.removeSyncListener(listenerId);
    return super.close();
  }

  Future<void> _onStateInit(
    DomainListStateInitRequested event,
    Emitter<DomainListState> emit,
  ) async {
    listenerId = _repo.addSyncListener(
      (id, item) {
        if (!isClosed) {
          switch (item) {
            case Domain _:
              add(DomainSyncRequested(domains: {id: item}));
              break;
            default:
          }
        }
      },
      (localChanges, remoteChanges) {
        if (!isClosed) {
          print('DomainListBloc: localChanges=$localChanges, remoteChanges=$remoteChanges');
        }
      }
    );
    User me = _repo.me;
    Map<String, Domain> domains = _repo.getModels<Domain>(me.domainsIds, listenerId);
    emit(state.copyWith(domains: () => domains));
  }

  Future<void> _onCreation(
    DomainCreationRequested event,
    Emitter<DomainListState> emit,
  ) async {
    User me = _repo.me;

    // Local-first: show the new domain immediately, persist after. A
    // persistence failure (e.g. offline/remote init failure) must not
    // make the button appear dead - the domain is already visible
    // locally.
    var newDomain = Domain(originatorId: me.id, title: event.title, storageKey: me.storageKey);
    emit(state.copyWith(domains: () => state.domains..addAll({newDomain.id: newDomain})));
    try {
      await me.linkTo(newDomain, listenerId);
      // Подписываемся на реестр нового домена для реалтайм-обновлений
      unawaited(_repo.updateRegistryWatches());
    } catch (error) {
      print('Domain creation persist failed (kept local-only): $error');
    }
  }

  Future<void> _onSync(
    DomainSyncRequested event,
    Emitter<DomainListState> emit,
  ) async {
    emit(state.copyWith(domains: () => state.domains..addAll(event.domains)));
  }
  
  Future<void> _onDeletion(
    DomainDeletionRequested event,
    Emitter<DomainListState> emit,
  ) async {
    if (event.domain.title == '') {
      return;
    }
    final domainToDelete = event.domain;
    User me = _repo.me;
    
    await me.unlinkFrom(domainToDelete);

    Map<String, Domain> domains = _repo.getModels<Domain>(me.domainsIds, listenerId);
    emit(state.copyWith(domains: () => domains));
  }

  Future<void> _onChanging(
    DomainChangingRequested event,
    Emitter<DomainListState> emit,
  ) async {
    // Пустое/пробельное имя не сохраняем: валидация живёт в диалоге,
    // здесь - страховка от программных вызовов.
    final title = event.title.trim();
    if (title.isEmpty) return;
    // Зеркало TaskListBloc._onTitleChanged: правим КОПИЮ домена (не
    // экземпляр из хранилища - он может уже стоять в очереди синка) и
    // сохраняем обычным путём - переименование доезжает до партнёра
    // через синк. Явный emit обязателен: sync-слушатель срабатывает
    // только на приход моделей с remote, локальное сохранение его не будит.
    final changed = event.domain.copyWith(title: title);
    await _repo.saveModel(changed, listenerId);
    emit(state.copyWith(domains: () => state.domains..addAll({changed.id: changed})));
  }
}

class DomainListState {
  const DomainListState({
    this.domains = const {}
  });
  final Map<String, Domain> domains;

  DomainListState copyWith({
    Map<String, Domain> Function()? domains,
  }) {
    return DomainListState(
      domains: domains != null ? domains() : this.domains,
    );
  }
}

sealed class DomainListEvent extends Equatable{
  const DomainListEvent();

  @override
  List<Object> get props => [];
}

final class DomainListStateInitRequested extends DomainListEvent {
  const DomainListStateInitRequested();
}

final class DomainCreationRequested extends DomainListEvent {
  const DomainCreationRequested(
    this.title
  );
  final String title;
}

final class DomainChangingRequested extends DomainListEvent {
  const DomainChangingRequested({
    required this.domain,
    required this.title,
  });
  final Domain domain;
  final String title;
}

final class DomainDeletionRequested extends DomainListEvent {
  const DomainDeletionRequested({
    required this.domain
  });
  final Domain domain;
}

final class DomainSyncRequested extends DomainListEvent {
  const DomainSyncRequested({
    required this.domains
  });
  final Map<String, Domain> domains;
}