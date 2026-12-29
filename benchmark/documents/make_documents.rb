# Rebuilds the three benchmark documents. Needs the prawn and prawn-table gems and pandoc:
#   gem install prawn prawn-table && ruby benchmark/documents/make_documents.rb benchmark/documents
# The committed files are what the published numbers were measured on; rebuilding may change them slightly.
require "prawn"
require "prawn/table"
require "fileutils"

out = ARGV.fetch(0)
FileUtils.mkdir_p(out)

def heading(pdf, text) = (pdf.move_down 8; pdf.text(text, size: 13, style: :bold); pdf.move_down 4)
def para(pdf, text) = (pdf.text(text, size: 10.5, leading: 2); pdf.move_down 6)
def table(pdf, rows) = (pdf.table(rows, header: true, cell_style: { size: 9.5, padding: 4 }) { row(0).font_style = :bold }; pdf.move_down 8)

# 1. SIMPLE: one-page FAQ PDF, one fact per answer.
Prawn::Document.generate(File.join(out, "1_simple_gym_membership_faq.pdf")) do |pdf|
  pdf.text "Ridgeline Fitness Club - Membership FAQ", size: 18, style: :bold
  pdf.move_down 10
  [
    ["What are the opening hours?", "We are open Monday to Friday from 5:00 AM to 11:00 PM, and Saturday and Sunday from 7:00 AM to 9:00 PM."],
    ["How much does membership cost?", "A monthly membership costs $49 per month. An annual membership costs $499 per year, paid up front."],
    ["Can I bring a guest?", "Members may bring one guest per visit. A guest pass costs $10."],
    ["How do I cancel my membership?", "Cancellations require 30 days' written notice. Email membership@ridgeline-fitness.example to cancel."],
    ["Can I freeze my membership?", "You can freeze your membership for up to 3 months per calendar year. A frozen membership costs $5 per month."],
    ["Are lockers and towels available?", "Day lockers are free to use. Padlocks are sold at the front desk for $8. Towels are provided free of charge."],
    ["Is there a minimum age?", "Members must be at least 16 years old. Teens aged 14 or 15 may join if a parent or guardian signs the membership form."],
    ["Is parking available?", "Parking in the club garage is free for the first 3 hours."]
  ].each do |q, a|
    pdf.text q, size: 11.5, style: :bold
    para(pdf, a)
  end
end

# 2. MEDIUM: employee handbook DOCX with sections, lists and a table (via pandoc).
md = <<~MD
  # Bluepine Labs Employee Handbook

  ## 1. Working hours and remote work

  Core hours are 10:00 to 16:00; outside core hours you can plan your own day. Employees may work remotely up to 2 days per week. Everyone is expected in the office on Tuesdays and Thursdays.

  ## 2. Leave

  - Annual leave: full-time employees receive 22 days of paid annual leave per year.
  - Carry-over: up to 5 unused days can be carried over to the next year and must be used by March 31. Any other unused days are lost.
  - Sick leave: 10 paid sick days per year. A doctor's note is required after 3 consecutive sick days.
  - Parental leave: 16 weeks of paid leave for the primary caregiver and 6 weeks for the secondary caregiver.

  ## 3. Expenses

  Expenses must be submitted within 60 days with receipts.

  | Expense | Limit | Notes |
  |---|---|---|
  | Meals while travelling | $45 per day | Alcohol is not reimbursed |
  | Hotel | $200 per night | $275 per night in New York and London |
  | Car mileage | $0.60 per mile | Only for business trips |
  | Home internet | $50 per month | Only for employees who work remotely |

  ## 4. Equipment

  Laptops are replaced every 3 years. Each employee also gets a one-time allowance of $300 for a monitor or other home-office equipment.

  ## 5. Learning budget

  Every employee has a learning budget of $1,500 per year for courses, books and conferences. Any single purchase over $500 needs approval from your manager.

  ## 6. Probation and notice

  New employees have a 90-day probation period. During probation the notice period is 1 week for either side. After probation the notice period is 4 weeks.

  ## 7. Security

  Report a lost or stolen laptop to it-security@bluepine.example within 24 hours. Passwords must be at least 14 characters long, and multi-factor authentication is required on all company accounts.

  ## 8. Performance reviews

  Performance reviews happen twice a year, in June and December. Salary changes take effect on January 1.
MD
File.write(File.join(out, "handbook.md"), md)
system("pandoc", File.join(out, "handbook.md"), "-o", File.join(out, "2_medium_employee_handbook.docx"), exception: true)
File.delete(File.join(out, "handbook.md"))

# 3. COMPLEX: multi-page service agreement PDF with definitions, tables, exceptions and cross-references.
Prawn::Document.generate(File.join(out, "3_complex_cloud_service_agreement.pdf")) do |pdf|
  pdf.text "Corvane Cloud - Master Service Agreement", size: 18, style: :bold
  pdf.text "Version 4.2, effective January 1, 2027", size: 10
  pdf.move_down 8

  heading(pdf, "1. Definitions")
  para(pdf, "\"Monthly Uptime Percentage\" means the total minutes in a calendar month minus the Downtime minutes, divided by the total minutes in that month.")
  para(pdf, "\"Downtime\" means any period in which the Service is unavailable to the Customer. Downtime does not include Scheduled Maintenance (Section 4) or Excluded Events (Section 5).")
  para(pdf, "\"Service Credit\" means a percentage of the monthly fee that Corvane credits to the Customer's account under Section 3.")

  heading(pdf, "2. Plans")
  table(pdf, [
    ["Plan", "Monthly fee", "Uptime commitment", "Support"],
    ["Starter", "$29", "99.5%", "Email only, response within 48 hours"],
    ["Business", "$199", "99.9%", "Email and chat, response within 8 business hours"],
    ["Enterprise", "$1,200", "99.95%", "24/7 phone, response within 1 hour, dedicated account manager"]
  ])
  para(pdf, "Annual plans are billed for 12 months up front and receive a 15% discount on the monthly fee.")

  pdf.start_new_page
  heading(pdf, "3. Service Credits")
  para(pdf, "If the Monthly Uptime Percentage falls below the uptime commitment of the Customer's plan, the Customer is eligible for the following Service Credit:")
  table(pdf, [
    ["Monthly Uptime Percentage", "Service Credit"],
    ["Below the plan commitment but at least 99.0%", "10% of the monthly fee"],
    ["Below 99.0% but at least 95.0%", "25% of the monthly fee"],
    ["Below 95.0%", "50% of the monthly fee"]
  ])
  para(pdf, "Service Credits are capped at 50% of the monthly fee for any month. Credits are applied to future invoices and are never paid out in cash. To receive a credit, the Customer must open a support ticket within 30 days after the end of the affected month.")
  para(pdf, "Exception: the Starter plan is not eligible for Service Credits.")

  heading(pdf, "4. Scheduled Maintenance")
  para(pdf, "Scheduled Maintenance takes place on Sundays between 02:00 and 04:00 UTC. Corvane gives at least 72 hours' notice by email. Up to 4 hours of Scheduled Maintenance per month is not counted as Downtime; any maintenance beyond 4 hours in a month counts as Downtime.")

  heading(pdf, "5. Excluded Events")
  para(pdf, "Downtime caused by the Customer's own code or configuration, by attacks the Customer did not protect against with the provided firewall, or by force majeure events such as natural disasters is an Excluded Event and does not count as Downtime.")

  pdf.start_new_page
  heading(pdf, "6. Billing and Payment")
  para(pdf, "Fees are invoiced monthly in advance and are due within 30 days of the invoice date (net 30). Late payments accrue interest of 1.5% per month. If an invoice is more than 15 days overdue, Corvane may suspend the Service after giving 5 days' written notice.")
  para(pdf, "Corvane may change prices with 45 days' notice, and no more than once in any 12-month period.")

  heading(pdf, "7. Support Severity Levels")
  table(pdf, [
    ["Severity", "Meaning", "Business plan response", "Enterprise plan response"],
    ["Severity 1", "Service is down for all users", "4 hours", "15 minutes"],
    ["Severity 2", "A major feature does not work", "8 business hours", "1 hour"],
    ["Severity 3", "Questions and minor issues", "2 business days", "8 hours"]
  ])

  heading(pdf, "8. Data, Backups and Location")
  para(pdf, "Customer data is backed up every day. Backups are kept for 35 days, or 90 days on the Enterprise plan. The Customer chooses a data region (EU or US) when signing up. Moving data to the other region requires a migration fee of $500.")
  para(pdf, "Corvane notifies the Customer of a security incident affecting their data within 72 hours of discovering it, or within 24 hours on the Enterprise plan.")

  pdf.start_new_page
  heading(pdf, "9. Term and Termination")
  para(pdf, "Either party may terminate a monthly plan with 60 days' written notice. If a Customer ends an annual plan early, the Customer must pay 50% of the fees remaining for the rest of the term. If Corvane terminates an annual plan without cause, Corvane refunds the unused fees on a pro-rata basis.")
  para(pdf, "After termination, the Customer can export their data for 30 days. Corvane then deletes all Customer data within 60 days.")

  heading(pdf, "10. Limitation of Liability")
  para(pdf, "Corvane's total liability under this Agreement is limited to the fees the Customer paid in the 12 months before the claim. Neither party is liable for indirect or consequential damages, such as lost profits.")

  heading(pdf, "11. Governing Law")
  para(pdf, "This Agreement is governed by the laws of the State of Delaware, USA. Disputes are resolved by arbitration in Wilmington, Delaware.")
end

puts Dir[File.join(out, "*")].sort
