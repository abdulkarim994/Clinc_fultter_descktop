import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../data/search/patient_search_session.dart';
import '../patients/patient_registry_open.dart';
import '../patients/patient_search_factory.dart';

/// The visit editor never queries history on keystrokes. Search runs on
/// explicit submission and only a verified registry ID can be returned.
class EntryPatientPicker extends ConsumerStatefulWidget {
  const EntryPatientPicker({
    super.key,
    required this.clinic,
    required this.initial,
  });
  final String clinic, initial;

  @override
  ConsumerState<EntryPatientPicker> createState() => _PickerState();
}

class _PickerState extends ConsumerState<EntryPatientPicker> {
  late final PatientSearchSession session;
  late final TextEditingController query;
  String? opening;
  String? error;

  @override
  void initState() {
    super.initState();
    session = createAppPatientSearchSession(
      ref,
      clinicFilter: () => widget.clinic,
      registeredOnly: true,
    );
    query = TextEditingController(text: widget.initial);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && query.text.trim().length >= 2) submit();
    });
  }

  @override
  void dispose() {
    session.dispose();
    query.dispose();
    super.dispose();
  }

  void submit() {
    final text = query.text.trim();
    if (opening != null || text == session.query || text.length < 2) return;
    FocusScope.of(context).unfocus();
    session.runNow(text);
  }

  Future<void> select(PatientSearchHit hit) async {
    if (opening != null || !hit.registered) return;
    final token = session.token;
    final sync = ref.read(syncContextProvider);
    bool current() =>
        mounted &&
        token == session.token &&
        session.hits.any(
          (h) => h.registered && h.id == hit.id && h.name == hit.name,
        );
    if (!current()) return;
    setState(() {
      opening = hit.id;
      error = null;
    });
    final result = await ensurePatientRegistryIdentity(
      repos: ref.read(reposProvider),
      contextAtStart: sync,
      currentContext: () => ref.read(syncContextProvider),
      currentRepos: () => ref.read(reposProvider),
      isCurrent: current,
      patientId: hit.id,
      patientName: hit.name,
      searchCold: (name) => ref
          .read(syncEngineProvider)
          .loadSelectedRegistryRow(id: hit.id, name: name, isCurrent: current),
    );
    if (!mounted) return;
    if (current() && result == PatientRegistryOpenResult.ready) {
      Navigator.pop(context, hit);
      return;
    }
    setState(() {
      opening = null;
      error = 'تعذّر التحقق من الملف. أعد اختيار المريض بعد تحديث البيانات.';
    });
  }

  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.all(12),
    child: SizedBox(
      width: 530,
      height: 470,
      child: CustomScrollView(
        primary: false,
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.all(16),
            sliver: SliverToBoxAdapter(
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'اختيار ملف من ${widget.clinic}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      CloseButton(onPressed: () => Navigator.pop(context)),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: query,
                    autofocus: widget.initial.trim().length < 2,
                    textInputAction: TextInputAction.search,
                    enabled: opening == null,
                    onSubmitted: (_) => submit(),
                    onChanged: (_) {
                      session.setQuery('');
                      if (error != null) setState(() => error = null);
                    },
                    decoration: InputDecoration(
                      labelText: 'الاسم أو الهاتف أو رقم الملف',
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        tooltip: 'بحث',
                        onPressed: submit,
                        icon: const Icon(Icons.search),
                      ),
                    ),
                  ),
                  if (error != null)
                    Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                ],
              ),
            ),
          ),
          ListenableBuilder(
            listenable: session,
            builder: (context, _) {
              final hits = session.hits.where((h) => h.registered).toList();
              return SliverList.list(
                children: [
                  for (final h in hits)
                    ListTile(
                      key: ValueKey('entry-hit-${h.id}'),
                      enabled: opening == null,
                      leading: const Icon(Icons.person_outline),
                      title: Text(
                        h.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        h.fileCode.isEmpty
                            ? 'ملف مسجّل'
                            : 'رقم الملف  ${h.fileCode}',
                      ),
                      trailing: opening == h.id
                          ? const SizedBox.square(
                              dimension: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.chevron_left),
                      onTap: () => select(h),
                    ),
                  if (session.loadingMore || session.loadingFirstPage)
                    const LinearProgressIndicator()
                  else if (session.failure != null)
                    TextButton(
                      onPressed: session.retry,
                      child: const Text('تعذّر البحث، إعادة المحاولة'),
                    )
                  else if (session.hasMore)
                    TextButton(
                      onPressed: session.loadMore,
                      child: const Text('عرض المزيد'),
                    )
                  else if (hits.isEmpty)
                    Center(
                      child: Text(
                        session.query.isEmpty
                            ? 'اكتب حرفين على الأقل واضغط Enter'
                            : 'لا توجد ملفات مسجّلة مطابقة في هذه العيادة',
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    ),
  );
}
