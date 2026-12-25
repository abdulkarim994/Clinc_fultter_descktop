/// Sparse owner dashboard: display confirmed exact-assigned server row counts
/// only. Never recalculate income/clinic finance from the partial local store.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/money.dart' show fromCents;
import '../../core/utils/week_start.dart' show addDaysYmd;
import '../../data/cloud/scoped_calendar_page.dart' show calendarDate;
import '../../data/cloud/scoped_day_activity.dart';
import '../../data/cloud/supabase_range_fetch.dart';
import '../../data/cloud/supabase_transport.dart';
import '../appointments/appt_lifecycle.dart' show clinicsOf;
import '../print/treatment_tables.dart' show formatNumber;

final scopedDayActivityTransportProvider = Provider.autoDispose<ScopedDayActivityTransport?>((ref) {
  final t = ref.watch(transportProvider);
  if (t is ScopedDayActivityTransport) return t as ScopedDayActivityTransport;
  if (t is SupabaseTransport) {
    final range = SupabaseEntityRangeFetch(t);
    ref.onDispose(range.close);
    return range;
  }
  return null;
});

typedef _DayKey = ({String owner,String clinic,String day,int epoch});
final _activityProvider = FutureProvider.autoDispose.family<ScopedDayActivity,_DayKey>((ref,key) async {
  final epoch = ref.watch(accountEpochProvider);
  final db = ref.watch(localDbProvider);
  final transport = ref.watch(scopedDayActivityTransportProvider);
  if (!ref.watch(sparseReplicationProvider) || !ref.watch(onlineProvider) ||
      epoch != key.epoch || db.getOwnerUid() != key.owner || transport == null) {
    throw StateError('Scope unavailable');
  }
  final data = await transport.fetchScopedDayActivity(ScopedDayActivityRequest(owner:key.owner,
      clinic:key.clinic,day:key.day));
  if (!ref.mounted || ref.read(accountEpochProvider) != epoch ||
      !ref.read(sparseReplicationProvider) || !ref.read(onlineProvider) ||
      db.getOwnerUid() != key.owner) {
    throw StateError('Scope changed');
  }
  return data;
});

final scopedDayFinanceSubsetTransportProvider = Provider.autoDispose<ScopedDayFinanceSubsetTransport?>((ref) {
  final t = ref.watch(scopedDayActivityTransportProvider);
  return t is ScopedDayFinanceSubsetTransport ? t as ScopedDayFinanceSubsetTransport : null;
});

final _financeSubsetProvider = FutureProvider.autoDispose.family<ScopedDayFinanceSubset?,_DayKey>((ref,key) async {
  final epoch = ref.watch(accountEpochProvider);
  final db = ref.watch(localDbProvider);
  final transport = ref.watch(scopedDayFinanceSubsetTransportProvider);
  if (!ref.watch(sparseReplicationProvider) || !ref.watch(onlineProvider) ||
      epoch != key.epoch || db.getOwnerUid() != key.owner || transport == null) {
    return null;
  }
  final result = await transport.fetchScopedDayFinanceSubset(ScopedDayActivityRequest(
      owner:key.owner,clinic:key.clinic,day:key.day));
  if (!ref.mounted || ref.read(accountEpochProvider) != epoch ||
      !ref.read(sparseReplicationProvider) || !ref.read(onlineProvider) ||
      db.getOwnerUid() != key.owner) {
    return null;
  }
  return result;
});

class _FinanceSubsetCard extends StatelessWidget {
  const _FinanceSubsetCard(this.result,this.currency);
  final ScopedDayFinanceSubset result;
  final String currency;
  @override
  Widget build(BuildContext context) {
    Widget amount(String label,int cents,String key) => ListTile(
      dense:true,title:Text(label),trailing:Text(
        '${formatNumber(fromCents(cents))} $currency',key:ValueKey(key)));
    return Card(key:const Key('sparse-daily-finance-subset'),child:Column(children:[
      const ListTile(title:Text('مؤشرات مالية جزئية مؤكدة من الخادم فقط'),
        subtitle:Text('دفعات علاج مباشرة ومصروفات منسوبة للعيادة، موجبة وبطرق دفع محددة، لا تشمل الديون أو التحاليل أو التركيبات أو المصروفات المشتركة أو المبالغ المرتجعة أو غير الواضحة أو التغييرات المحلية. لا تمثل إجمالي الدخل أو المصروفات.')),
      amount('دفعات علاج مباشرة نقداً',result.recordCash,'daily-partial-record-cash'),
      amount('دفعات علاج مباشرة تحويلاً',result.recordTransfer,'daily-partial-record-transfer'),
      amount('مصروفات منسوبة نقداً',result.expenseCash,'daily-partial-expense-cash'),
      amount('مصروفات منسوبة تحويلاً',result.expenseTransfer,'daily-partial-expense-transfer'),
    ]));
  }
}

class SparseDayActivityDashboard extends ConsumerWidget {
  const SparseDayActivityDashboard({super.key,this.initialDay});
  final String? initialDay;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final clinics = clinicsOf(ref.watch(appConfigProvider));
    final owner = ref.watch(localDbProvider).getOwnerUid();
    final epoch = ref.watch(accountEpochProvider);
    if (owner == null || owner.isEmpty || clinics.length != 1 ||
        clinics.single.trim().isEmpty) {
      return const Center(child: Text('ملخص النشاط السحابي غير متاح لهذا الحساب'));
    }
    return _SparseDay(key:ValueKey((owner,clinics.single,epoch,initialDay)),
      owner:owner,clinic:clinics.single,epoch:epoch,initialDay:initialDay);
  }
}

class _SparseDay extends ConsumerStatefulWidget {
  const _SparseDay({super.key, required this.owner,required this.clinic,
      required this.epoch,this.initialDay});
  final String owner,clinic;
  final int epoch;
  final String? initialDay;
  @override
  ConsumerState<_SparseDay> createState()=>_SparseDayState();
}

class _SparseDayState extends ConsumerState<_SparseDay> {
  late String _day;
  @override
  void initState() {
    super.initState();
    _day = calendarDate(DateTime.tryParse(widget.initialDay ?? '') ?? DateTime.now());
  }
  void _go(String day)=>setState(()=>_day=day);
  @override
  Widget build(BuildContext context) {
    final online=ref.watch(onlineProvider);
    final key=(owner:widget.owner,clinic:widget.clinic,day:_day,epoch:widget.epoch);
    final data=online ? ref.watch(_activityProvider(key)) : null;
    final finance=online ? ref.watch(_financeSubsetProvider(key)) : null;
    final verifiedFinance=finance?.asData?.value;
    return Directionality(textDirection:TextDirection.rtl,child:Column(
      key:const Key('sparse-day-activity-dashboard'),children:[
      Padding(padding:const EdgeInsets.all(12),child:Text('${widget.clinic} | نشاط اليوم المؤكد من الخادم',
          style:Theme.of(context).textTheme.titleMedium)),
      const Padding(padding:EdgeInsets.symmetric(horizontal:12),child:Text(
          'أعداد الصفوف المنسوبة لهذه العيادة فقط، ولا تمثل عدد المرضى أو الزيارات ولا تشمل التغييرات المحلية أو السجلات القديمة غير المنسوبة.')),
      Wrap(crossAxisAlignment:WrapCrossAlignment.center,children:[
        IconButton(tooltip:'اليوم السابق',onPressed:()=>_go(addDaysYmd(_day,-1)),icon:const Icon(Icons.chevron_left)),
        Text(_day,key:const Key('sparse-day-date')),
        IconButton(tooltip:'اليوم التالي',onPressed:()=>_go(addDaysYmd(_day,1)),icon:const Icon(Icons.chevron_right)),
        TextButton(onPressed:()=>_go(calendarDate(DateTime.now())),child:const Text('اليوم')),
        IconButton(tooltip:'انتقل إلى تاريخ',icon:const Icon(Icons.calendar_month),onPressed:() async {
          final date=await showDatePicker(context:context,initialDate:DateTime.parse(_day),
              firstDate:DateTime(1900),lastDate:DateTime(9998));
          if (mounted && date!=null) _go(calendarDate(date));
        }),
        IconButton(tooltip:'تحديث نشاط اليوم',onPressed:online ? (){
            ref.invalidate(_activityProvider(key));
            ref.invalidate(_financeSubsetProvider(key));
          } : null,
          icon:const Icon(Icons.refresh)),
      ]),
      const Card(child:Padding(padding:EdgeInsets.all(12),child:Text(
          'الدفتر المالي اليومي، الإجماليات المالية وإغلاق اليوم غير متاحة هنا حتى تكتمل مطابقتها مع الخادم.',
          key:Key('sparse-daily-finance-unavailable')))),
      Expanded(child:!online
          ? const Center(child:Text('لا يوجد اتصال؛ لا يمكن تأكيد نشاط اليوم'))
          : data!.when(skipLoadingOnRefresh:false,
            loading:()=>ListView(children:[for(var i=0;i<3;i++) const Card(child:SizedBox(height:60))]),
            error:(_,_)=>Center(child:Column(mainAxisSize:MainAxisSize.min,children:[
              const Text('تعذّر تحميل نشاط اليوم من الخادم'),
              TextButton(onPressed:()=>ref.invalidate(_activityProvider(key)),child:const Text('إعادة المحاولة')),
            ])),
            data:(summary)=>ListView(children:[
              _count('صفوف المواعيد (بما فيها الاستراحات)',summary.appointmentRows,'appointments'),
              _count('صفوف السجلات (بما فيها العمليات المالية)',summary.recordRows,'records'),
              _count('صفوف التركيبات',summary.prostheticRows,'prosthetics'),
              if (finance?.isLoading == true) const Card(child:SizedBox(height:60)),
              if (verifiedFinance != null) _FinanceSubsetCard(verifiedFinance,ref.watch(currencyProvider)),
              if (finance?.hasError == true) Card(child:ListTile(
                title:const Text('تعذّر تحميل المؤشرات المالية الجزئية'),
                trailing:TextButton(onPressed:()=>ref.invalidate(_financeSubsetProvider(key)),child:const Text('إعادة المحاولة')),
              )),
            ]),
          )),
      ]));
  }
  Widget _count(String label,int count,String section)=>Card(child:ListTile(
      title:Text(label),trailing:Text('$count',key:ValueKey('activity-$section'))));
}
