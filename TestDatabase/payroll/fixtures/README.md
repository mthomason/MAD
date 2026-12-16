# Payroll lab fixtures: provenance and licence

## `employees-1000.tsv`

This 1,000-row tab-separated fixture is test data for the opt-in payroll lab in
`TestDatabase/payroll/`, derived from the standard MySQL `employees` sample
database distributed by the `datacharmer/test_db` project at commit
`e324b56193ca506ab7cc1ab143a9153d8c4535d7`:

* Upstream: <https://github.com/datacharmer/test_db>
* Upstream licence text: `README.md` and `employees.sql` in that archive
* SHA-256 of this fixture: `8e23614baa657fd4580e34369fc1cba8f759963a29a7298d974dfc9a0e29e65c`

Attribution recorded by the upstream dataset:

* Original data created by Fusheng Wang and Carlo Zaniolo at Siemens Corporate
  Research (XML employee temporal dataset).
* Relational schema by Giuseppe Maxia.
* Conversion from XML to relational format by Patrick Crews.
* Copyright (C) 2007, 2008, MySQL AB.
* Upstream disclaimer: the data is fabricated and does not correspond to real
  people.

Licence: **Creative Commons Attribution-ShareAlike 3.0 Unported (CC BY-SA
3.0)**, <https://creativecommons.org/licenses/by-sa/3.0/>.  The upstream
notice reads:

> This work is licensed under the Creative Commons Attribution-Share Alike 3.0
> Unported License. To view a copy of this license, visit
> http://creativecommons.org/licenses/by-sa/3.0/ or send a letter to Creative
> Commons, 171 Second Street, Suite 300, San Francisco, California, 94105, USA.

Changes made for this fixture: the first 1,000 employees ordered by `emp_no`
were extracted with the columns `EmployeeId`, `FirstName`, `LastName`,
`Gender` and `HireDate` and written as UTF-8 tab-separated text with a header
row.  This adapted employee subset remains under CC BY-SA 3.0; the attribution
and licence notice above must accompany redistribution of this fixture.

The fixture is used only by the opt-in test lab
(`TestDatabase/payroll/lib/payroll_recipe.py` `small_employees()`), which
verifies its sha256 and employee-key digest before use.  The curated
redistributable samples in `Samples/Reports/Payroll/` do **not** use this
fixture: they are generated from deterministic synthetic employee records in
`payroll_recipe.py` (`synthetic_employees()`) with the same employee ids and
totals, so those sample folders contain no third-party data.
