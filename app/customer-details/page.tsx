import type {Metadata} from 'next';
import {CustomerDetailsForm} from '../../components/customer-details-form';
export const metadata:Metadata={title:'Your customer details',robots:{index:false,follow:false}};
export default function CustomerDetails() {
  return <main className="auth-page"><section className="auth-card customer-request-card"><p className="eyebrow">SECURE CUSTOMER FORM</p><h1>Your customer details</h1><p className="muted">Complete your details securely for the dealership. You do not need a staff account.</p><CustomerDetailsForm /></section></main>;
}
