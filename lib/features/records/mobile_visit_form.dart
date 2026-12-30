part of 'add_record_screen.dart';

/// Phone presentation of the existing form state and save pipeline.
extension _PhoneVisitLayout on _AddRecordScreenState {
  Widget _phoneBody({
    required List<String> clinics,
    required List<String> services,
    required List<String> payments,
    required JMap config,
    required String cur,
    required bool pros,
    required num prosNet,
    required double prosPctLive,
    required num prosDocShare,
    required num prosClinShare,
  }) {
    final colors = GlassColors.of(context);
    final fieldHeight = (MediaQuery.textScalerOf(context).scale(20) + 26).clamp(
      50.0,
      double.infinity,
    );
    const gap = SizedBox(height: 12);
    final textStyle = TextStyle(fontSize: 14, height: 1.3, color: colors.ink);
    InputDecoration decoration(String hint) => InputDecoration(
      hintText: hint,
      hintStyle: textStyle.copyWith(color: colors.faint),
      isDense: false,
      filled: false,
      border: const OutlineInputBorder(borderSide: BorderSide.none),
      enabledBorder: const OutlineInputBorder(borderSide: BorderSide.none),
      focusedBorder: const OutlineInputBorder(borderSide: BorderSide.none),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      constraints: BoxConstraints.tightFor(height: fieldHeight),
    );
    Widget field(String label, Widget child, {Key? key}) => _PhoneVisitField(
      key: key,
      label: label,
      height: fieldHeight,
      child: child,
    );
    Widget pair(Widget first, Widget second) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: first),
        const SizedBox(width: 12),
        Expanded(child: second),
      ],
    );
    Widget heading(String label, IconData icon) => Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 12),
      child: Row(
        children: [
          Icon(icon, size: 18, color: colors.brandIcon),
          const SizedBox(width: 8),
          Text(
            label,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              color: colors.brandText,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(child: Divider(color: colors.line, height: 1)),
        ],
      ),
    );
    Widget input(
      String label,
      String key,
      TextEditingController controller, {
      bool numeric = false,
      ValueChanged<String>? changed,
    }) => field(
      label,
      TextField(
        textAlignVertical: TextAlignVertical.center,
        key: Key(key),
        controller: controller,
        style: textStyle,
        textAlign: TextAlign.center,
        textDirection: numeric ? TextDirection.ltr : null,
        keyboardType: numeric
            ? const TextInputType.numberWithOptions(decimal: true)
            : TextInputType.text,
        textInputAction: TextInputAction.next,
        decoration: decoration(numeric ? '0' : ''),
        onChanged: changed,
      ),
    );
    Widget choice(
      String label,
      String key,
      String value,
      List<String> options,
      ValueChanged<String> changed, {
      Widget? trailing,
    }) => field(
      label,
      Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: InkWell(
              key: Key(key),
              borderRadius: BorderRadius.circular(12),
              onTap: () async {
                FocusManager.instance.primaryFocus?.unfocus();
                final selected = await showMobileChoicePicker<String>(
                  context,
                  title: label,
                  options: options,
                  label: (v) => v,
                  selectedValue: value.isEmpty ? null : value,
                );
                if (selected != null && mounted) changed(selected);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    if (trailing != null)
                      SizedBox(
                        width: 40,
                        child: Icon(
                          Icons.expand_more_rounded,
                          size: 20,
                          color: colors.mut2,
                        ),
                      )
                    else
                      const SizedBox(width: 20),
                    Expanded(
                      child: Text(
                        value.isEmpty ? 'اختر $label' : value,
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textStyle.copyWith(
                          color: value.isEmpty ? colors.faint : colors.ink,
                        ),
                      ),
                    ),
                    if (trailing == null)
                      Icon(
                        Icons.expand_more_rounded,
                        size: 20,
                        color: colors.mut2,
                      ),
                  ],
                ),
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );

    final header = widget.workspaceHeader ? const SizedBox.shrink() : Padding(
      key: const Key('mobile-visit-header'),
      padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 8, 8),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(9),
            decoration: BoxDecoration(
              color: colors.brand600.withValues(alpha: .10),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              Icons.note_add_outlined,
              size: 21,
              color: colors.brandIcon,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              widget.editEntry == null ? 'زيارة جديدة' : 'تعديل زيارة',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                color: colors.brandText,
              ),
            ),
          ),
          IconButton(
            key: const Key('mobile-visit-close'),
            tooltip: 'إغلاق',
            onPressed: () => Navigator.of(context).maybePop(),
            icon: Icon(Icons.close_rounded, color: colors.mut2),
          ),
        ],
      ),
    );
    final fields = <Widget>[
      Row(
        children: [
          Expanded(
            child: heading('بيانات المريض', Icons.person_outline_rounded),
          ),
          if (widget.editEntry == null)
            IconButton(
              key: const Key('entry-patient-search'),
              tooltip: 'بحث بالاسم أو الهاتف',
              onPressed: _saving || clinic.isEmpty
                  ? null
                  : _chooseExistingPatient,
              icon: Icon(Icons.person_search_outlined, color: colors.brandIcon),
            ),
        ],
      ),
      pair(
        field(
          'التاريخ',
          InkWell(
            key: const Key('rec-date'),
            onTap: () async {
              final picked = await showDatePicker(
                context: context,
                initialDate: DateTime.parse(date),
                firstDate: DateTime(2020),
                lastDate: DateTime(2035),
              );
              if (picked != null && mounted) {
                _updatePhone(
                  () => date =
                      '${picked.year.toString().padLeft(4, '0')}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}',
                );
              }
            },
            child: Row(
              children: [
                const SizedBox(width: 40),
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      _enDate(date),
                      key: const Key('rec-date-text'),
                      textDirection: TextDirection.ltr,
                      textAlign: TextAlign.center,
                      style: textStyle.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
                SizedBox(
                  width: 40,
                  child: IconButton(
                    key: const Key('rec-today'),
                    tooltip: 'اليوم',
                    onPressed: () {
                      _updatePhone(() => date = getCurrentDate());
                      ref.read(viewDayProvider.notifier).state =
                          getCurrentDate();
                      ref.read(ledgerDayProvider.notifier).state =
                          getCurrentDate();
                    },
                    icon: Icon(
                      Icons.today_rounded,
                      size: 18,
                      color: colors.brandIcon,
                    ),
                  ),
                ),
              ],
            ),
          ),
          key: const Key('mobile-date-frame'),
        ),
        field(
          'رقم الملف',
          widget.editEntry == null
              ? FileCodeBox(
                  controller: fileCodeCtl,
                  fieldKey: const Key('rec-file-code'),
                  compact: true,
                  decoration: decoration('102AB'),
                  textStyle: textStyle.copyWith(fontWeight: FontWeight.w800),
                  onChanged: (_) => fileCodeEdited = true,
                )
              : Center(child: Text(_originalFileCode, style: textStyle)),
          key: const Key('mobile-code-frame'),
        ),
      ),
      gap,
      choice(
        'العيادة',
        'rec-clinic',
        clinic,
        clinics,
        _changeClinic,
        trailing: _pinBtn(date: false),
      ),
      gap,
      pair(
        field(
          'اسم المريض',
          TextField(
            textAlignVertical: TextAlignVertical.center,
            key: const Key('rec-name'),
            textAlign: TextAlign.center,
            controller: nameCtl,
            focusNode: nameFocus,
            style: textStyle,
            textInputAction: TextInputAction.next,
            decoration: decoration('أدخل اسم المريض'),
            onChanged: (_) => _identityChanged(phone: false),
          ),
        ),
        field(
          'رقم الهاتف',
          TextField(
            textAlignVertical: TextAlignVertical.center,
            key: const Key('rec-phone'),
            controller: phoneCtl,
            style: textStyle,
            keyboardType: TextInputType.phone,
            textDirection: TextDirection.ltr,
            textAlign: TextAlign.center,
            textInputAction: TextInputAction.next,
            decoration: decoration('09XXXXXXXX').copyWith(
              contentPadding: showPhone2
                  ? null
                  : const EdgeInsetsDirectional.only(start: 40),
              suffixIconConstraints: const BoxConstraints.tightFor(width: 40),
              suffixIcon: showPhone2
                  ? null
                  : IconButton(
                      key: const Key('rec-phone2-add'),
                      tooltip: 'رقم ثانٍ',
                      onPressed: () => _updatePhone(() => showPhone2 = true),
                      icon: Icon(
                        Icons.add_rounded,
                        size: 20,
                        color: colors.brandIcon,
                      ),
                    ),
            ),
            onChanged: (_) => _identityChanged(phone: true),
          ),
        ),
      ),
      if (showPhone2) ...[
        gap,
        field(
          'رقم هاتف إضافي',
          TextField(
            textAlignVertical: TextAlignVertical.center,
            key: const Key('rec-phone2'),
            controller: phone2Ctl,
            style: textStyle,
            keyboardType: TextInputType.phone,
            textDirection: TextDirection.ltr,
            textAlign: TextAlign.center,
            textInputAction: TextInputAction.next,
            decoration: decoration('اختياري').copyWith(
              contentPadding: const EdgeInsetsDirectional.only(start: 40),
              suffixIconConstraints: const BoxConstraints.tightFor(width: 40),
              suffixIcon: IconButton(
                key: const Key('rec-phone2-del'),
                tooltip: 'حذف الرقم الإضافي',
                onPressed: () => _updatePhone(() {
                  showPhone2 = false;
                  phone2Ctl.clear();
                }),
                icon: Icon(Icons.close_rounded, size: 20, color: colors.mut2),
              ),
            ),
          ),
        ),
      ],
      heading('المعالجة', Icons.medical_services_outlined),
      choice(
        'نوع المعالجة',
        'rec-service',
        service,
        services,
        (v) => _updatePhone(() {
          service = v;
          if (isDocumentationOnly(service)) {
            amountCtl.text = '0';
            isDebt = false;
            firstPayCtl.clear();
            return;
          }
          final prices = config['servicePrices'];
          final price = kVariablePriceServices.contains(service)
              ? null
              : (prices is Map ? prices[service] : null);
          if (jsNumOr0(price) > 0) {
            amountCtl.text = formatEditableAmount(jsNumOr0(price));
          }
        }),
      ),
      if (pros) ...[
        gap,
        choice('المختبر', 'rec-labname', labName, labsList(config), (v) {
          labName = v;
          _onLabChanged(labTypesFor(config, labName));
        }),
        gap,
        choice(
          'نوع التركيبة',
          'rec-prostype',
          prosType,
          [for (final type in labTypesFor(config, labName)) '${type['name']}'],
          (v) {
            prosType = v;
            _onProsTypeChange(labTypesFor(config, labName));
          },
        ),
        gap,
        pair(
          input(
            'عدد الوحدات',
            'rec-prosunits',
            prosUnitsCtl,
            numeric: true,
            changed: (_) => _onUnitsChange(),
          ),
          input(
            'سعر الوحدة',
            'rec-prosunitprice',
            prosUnitPriceCtl,
            numeric: true,
            changed: (_) => _onUnitsChange(),
          ),
        ),
        gap,
        input(
          'قيمة المعمل ($cur)',
          'rec-lab',
          labValueCtl,
          numeric: true,
          changed: (_) => _updatePhone(() {}),
        ),
      ],
      heading('القيمة والدفع', Icons.account_balance_wallet_outlined),
      if (_isDoc)
        Container(
          key: const Key('rec-amount-locked'),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: colors.surface2,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            'زيارة مراجعة · لا تُسجّل قيمة أو دفعة',
            style: textStyle.copyWith(color: colors.mut),
          ),
        )
      else ...[
        pair(
          field(
            'قيمة الزيارة ($cur)',
            TextField(
              textAlignVertical: TextAlignVertical.center,
              key: const Key('rec-amount'),
              controller: amountCtl,
              style: textStyle.copyWith(fontWeight: FontWeight.w700),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              textAlign: TextAlign.center,
              textInputAction: TextInputAction.next,
              decoration: decoration('0').copyWith(
                contentPadding: const EdgeInsetsDirectional.only(start: 40),
                suffixIconConstraints: const BoxConstraints.tightFor(width: 40),
                suffixIcon: IconButton(
                  key: const Key('rec-calc'),
                  tooltip: 'الحاسبة',
                  onPressed: _openCalcInsert,
                  icon: Icon(
                    Icons.calculate_outlined,
                    color: colors.brandIcon,
                    size: 20,
                  ),
                ),
              ),
              onChanged: (_) => _updatePhone(() {}),
            ),
          ),
          choice(
            'طريقة الدفع',
            'rec-payment',
            payment,
            payments,
            (v) => _updatePhone(() => payment = v),
          ),
        ),
        gap,
        _formToggleCard(
          switchKey: const Key('rec-debt'),
          value: isDebt,
          onChanged: (v) => _updatePhone(() => isDebt = v),
          label: 'تسجيل كدين',
          active: isDebt,
        ),
        if (isDebt) ...[
          gap,
          input(
            'الدفعة الأولى ($cur)',
            'rec-firstpay',
            firstPayCtl,
            numeric: true,
          ),
        ],
      ],
      if (pros) ...[
        gap,
        _previewRow(
          'صافي الربح:',
          formatNumber(prosNet),
          colors.brandText,
          key: const Key('pros-net'),
        ),
        if (ref.watch(ratesEnabledProvider)) ...[
          _previewRow(
            'نسبة الطبيب (${prosPctLive.toStringAsFixed(0)}%):',
            formatNumber(prosDocShare),
            colors.brandText,
            key: const Key('pros-doc'),
          ),
          _previewRow(
            'نسبة العيادة (${(100 - prosPctLive).toStringAsFixed(0)}%):',
            formatNumber(prosClinShare),
            colors.brandText,
            key: const Key('pros-clin'),
          ),
        ],
      ],
      heading('تفاصيل إضافية', Icons.tune_rounded),
      _formToggleCard(
        switchKey: const Key('rec-report-tgl'),
        value: hasReport,
        onChanged: (v) {
          if (v) {
            _updatePhone(() => hasReport = true);
            _openReport();
          } else {
            _updatePhone(() {
              hasReport = false;
              reportEntries = [];
              reportMeta = {};
            });
          }
        },
        label: hasReport && reportEntries.isNotEmpty
            ? 'تحديد الأسنان (${teethCount(reportEntries)})'
            : 'تحديد الأسنان',
        active: hasReport,
        labelKey: const Key('rec-report-open'),
        onLabelTap: hasReport ? _openReport : null,
      ),
      gap,
      KeyedSubtree(
        key: _medicalAnchor,
        child: _formToggleCard(
          switchKey: const Key('rec-medical-tgl'),
          value: _hasMedical,
          onChanged: (_) => _openMedicalInfo(),
          label: 'المعلومات الطبية',
          active: _hasMedical,
          labelKey: const Key('rec-medical-open'),
          onLabelTap: _openMedicalInfo,
        ),
      ),
      if (widget.editEntry == null && triAnalysesEnabled(config)) ...[
        gap,
        _formToggleCard(
          switchKey: const Key('rec-analysis-toggle'),
          value: hasAnalysis,
          onChanged: (v) => _updatePhone(() {
            hasAnalysis = v;
            if (v) {
              analysisPay = (payment == 'كاش' || payment == 'تحويل')
                  ? payment
                  : 'كاش';
            }
          }),
          label: 'التحاليل الثلاثية',
          active: hasAnalysis,
        ),
      ],
      if (hasAnalysis) ...[
        gap,
        choice(
          'طريقة دفع التحاليل الثلاثية',
          'rec-analysis-pay',
          analysisPay,
          const ['كاش', 'تحويل'],
          (v) => _updatePhone(() => analysisPay = v),
        ),
      ],
      gap,
      input('معلومات مختصرة (اختياري)', 'rec-notes', notesCtl),
      const SizedBox(height: 20),
    ];
    final footer = Container(
      key: const Key('mobile-visit-footer'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(top: BorderSide(color: colors.line, width: .8)),
      ),
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            Expanded(
              child: FilledButton(
                key: const Key('rec-save'),
                onPressed: _saveDisabled ? null : _save,
                style: FilledButton.styleFrom(
                  backgroundColor: colors.brand600,
                  foregroundColor: Colors.white,
                  minimumSize: const Size(0, 48),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: Text(
                  _saving
                      ? 'جارٍ الحفظ…'
                      : widget.editEntry == null
                      ? 'حفظ الزيارة'
                      : 'حفظ التعديل',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
            if (widget.editEntry == null) ...[
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton(
                  key: const Key('rec-save-more'),
                  onPressed: _saveDisabled ? null : () => _save(keepOpen: true),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: colors.brandText,
                    minimumSize: const Size(0, 48),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 12,
                    ),
                    side: BorderSide(color: colors.line),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text(
                    'حفظ وإضافة أخرى',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        // Older embedders may supply an unbounded scroll container. The modal
        // route supplies tight bounds and always uses the single internal viewport.
        if (!constraints.hasBoundedHeight) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              header,
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(children: fields),
              ),
              footer,
            ],
          );
        }
        // In short landscape windows the keyboard can leave less room than
        // the fixed bars alone. Keep the same viewport and focused fields.
        final short = constraints.maxHeight < (widget.workspaceHeader ? 118 : 180);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (constraints.maxHeight >= 90)
              header
            else
              const SizedBox.shrink(),
            Divider(height: 1, color: colors.line),
            Expanded(
              child: SingleChildScrollView(
                key: const Key('mobile-visit-content'),
                controller: widget.scrollController,
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [...fields, if (short) footer],
                ),
              ),
            ),
            if (!short) footer,
          ],
        );
      },
    );
  }
}

/// The same visible frame owns the height for text, date, file and pickers.
class _PhoneVisitField extends StatefulWidget {
  const _PhoneVisitField({
    super.key,
    required this.label,
    required this.height,
    required this.child,
  });
  final String label;
  final double height;
  final Widget child;
  @override
  State<_PhoneVisitField> createState() => _PhoneVisitFieldState();
}

class _PhoneVisitFieldState extends State<_PhoneVisitField> {
  bool focused = false;
  @override
  Widget build(BuildContext context) {
    final colors = GlassColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 5),
          child: Text(
            widget.label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: colors.mut,
            ),
          ),
        ),
        Focus(
          canRequestFocus: false,
          onFocusChange: (value) => setState(() => focused = value),
          child: Container(
            height: widget.height,
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: focused ? colors.brandIcon : colors.line,
                width: focused ? 1.4 : .85,
              ),
            ),
            child: widget.child,
          ),
        ),
      ],
    );
  }
}
