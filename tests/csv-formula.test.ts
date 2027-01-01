import {describe,expect,it} from 'vitest';
import {reportCsv,type SalesReport} from '../lib/reports';

const base:SalesReport={
  generated_at:'2026-10-01T00:00:00Z',start_date:'2026-10-01',end_date:'2026-10-31',profit_allowed:true,
  outstanding:0,refundable:0,undated_sales:0,
  summary:{sales_count:0,gross:0,credits:0,revenue:0,cash:0,cost:0,overhead:0,missing_costs:0,profit:0},
  months:[{month:'2026-10',sales_count:1,gross:100,credits:0,revenue:100,cash:50,cost:20,overhead:0,missing_costs:0,profit:-5}],
};

describe('CSV export formula injection',()=>{
  it('prefixes spreadsheet formula markers in text cells and leaves numbers numeric',()=>{
    const csv=reportCsv({...base,months:[{...base.months[0],month:'=CMD()'}]});
    expect(csv).toContain('"\'=CMD()"');
    expect(csv).toContain('"-5"');
    expect(csv).not.toContain('"\'-5"');
  });
  it('neutralises +, -, @ and tab prefixes in text cells',()=>{
    for(const month of ['+1+1','-2+3','@SUM(A1)','\tTAB']) {
      expect(reportCsv({...base,months:[{...base.months[0],month}]})).toContain(`"'${month}"`);
    }
  });
});
