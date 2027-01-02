// RFC #211, D2: холодный контур копии. PR-1 - контракт, формат KCB1,
// крипто ключей и манифеста; ColdBlobProvider-адаптеры (WebDAV/S3/OAuth/файл) -
// PR-3/4/5, координатор ColdBackup - PR-2. Холодный контур НЕ RemoteStorage:
// общий код - в слое repository, транспорт - тонкий адаптер (видение 24.12).
library;

export 'cold_backup.dart';
export 'cold_blob_provider.dart';
export 'cold_format.dart';
export 'cold_keys.dart';
export 'cold_manifest.dart';
export 'cold_packer.dart';
export 'cold_restore.dart';
export 'secret_store.dart';
export 'providers/cold_provider_exception.dart';
export 'providers/s3_provider.dart';
export 'providers/s3_signer.dart';
export 'providers/webdav_provider.dart';
