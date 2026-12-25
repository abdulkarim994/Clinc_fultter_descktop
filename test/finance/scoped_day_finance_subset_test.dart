import 'package:dental_clinic_flutter/data/cloud/scoped_day_activity.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final request=ScopedDayActivityRequest(owner:'owner',clinic:'A',day:'2027-01-02');
  Map<String,Object?> answer()=> {
    'protocol':1,'actor':'owner','clinic':'A','day':'2027-01-02',
    'scope':'positive_exact_cents_direct_records_and_assigned_expenses_only',
    'amounts':{'record_cash':1015,'record_transfer':123,'expense_cash':200,'expense_transfer':500},
  };
  test('strict exact-cent subset, never complete totals',(){
    final data=ScopedDayFinanceSubset.decode(answer(),request);
    expect(data.recordCash,1015);
    expect(data.recordTransfer,123);
    expect(data.expenseCash,200);
    expect(data.expenseTransfer,500);
    expect(data.certifiesFinancialTotals,isFalse);
    for(final invalid in [
      {...answer(),'actor':'other'},
      {...answer(),'clinic':'B'},
      {...answer(),'day':'2027-01-03'},
      {...answer(),'scope':'complete'},
      {...answer(),'total':1840},
      {...answer(),'amounts':{'record_cash':10.5,'record_transfer':0,'expense_cash':0,'expense_transfer':0}},
      {...answer(),'amounts':{'record_cash':-1,'record_transfer':0,'expense_cash':0,'expense_transfer':0}},
    ]){
      expect(()=>ScopedDayFinanceSubset.decode(invalid,request),throwsFormatException);
    }
  });
}
