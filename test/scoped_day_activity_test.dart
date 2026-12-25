import 'package:dental_clinic_flutter/data/cloud/scoped_day_activity.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final req=ScopedDayActivityRequest(owner:'qa-owner',clinic:'qa-clinic',day:'2026-12-31');
  Map<String,Object?> data()=>{
    'protocol':1,'actor':'qa-owner','clinic':'qa-clinic','day':'2026-12-31',
    'scope':'exact_assigned_live_rows_only','counts':{
      'appointment_rows':21,'record_rows':0,'prosthetic_rows':5,
    },
  };
  test('exact server integer row counts do not certify day or finance',(){
    final parsed=ScopedDayActivity.decode(data(),req);
    expect(parsed.appointmentRows,21);
    expect(parsed.recordRows,0);
    expect(parsed.prostheticRows,5);
    expect(parsed.certifiesCompleteDay,isFalse);
    expect(parsed.certifiesFinancialTotals,isFalse);
    expect(req.parameters,{'p_clinic':'qa-clinic','p_day':'2026-12-31'});
  });
  test('wrong actor/clinic/day and malformed/financial counts fail closed',(){
    for(final raw in [
      {...data(),'actor':'other'}, {...data(),'clinic':'other'},
      {...data(),'day':'2027-01-01'}, {...data(),'error':'forbidden'},
      {...data(),'scope':'all'}, {...data(),'income':100},
      {...data(),'counts':{'appointment_rows':-1,'record_rows':0,'prosthetic_rows':5}},
      {...data(),'counts':{'appointment_rows':1.5,'record_rows':0,'prosthetic_rows':5}},
      {...data(),'counts':{'appointment_rows':1,'record_rows':'0','prosthetic_rows':5}},
      {...data(),'counts':{'appointment_rows':1,'record_rows':0,'income':5}},
    ]) {
      expect(()=>ScopedDayActivity.decode(raw,req),throwsFormatException);
    }
    expect(()=>ScopedDayActivityRequest(owner:'qa-owner',clinic:'qa-clinic',day:'2026-12-32'),throwsArgumentError);
  });
}
