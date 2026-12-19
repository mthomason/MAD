//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.IO;
using Mad.Designer.Windows.Engine;
using Mad.Designer.Windows.Infrastructure;
using Mad.Designer.Windows.Models;
using Mad.Designer.Windows.ViewModels;

namespace Mad.Designer.Windows.Tests;

/// <summary>Definition integrity across the Windows designer's duplicate and
/// delete/undo paths for field images, barcodes and formula-linked aggregates.</summary>
[Collection("Engine")]
public sealed class ElementDefinitionIntegrityTests
{
    private const string Query =
        "SELECT Customer.FirstName, Customer.LastName, Customer.City FROM Customer WHERE Customer.Country = 'United Kingdom';";

    [Fact]
    public async Task FieldImage_DuplicateAndUndoPreservePresentationAndField()
    {
        string sqlite = CopyChinookToTemp();
        string mad = Path.Combine(Path.GetTempPath(), $"mad-def-image-{Guid.NewGuid():N}.mad");
        try
        {
            await using var service = new EngineService();
            var open = await service.CreateAsync(mad, new ConnectionSpec(ConnectionDriver.Sqlite3, sqlite, null, null, null, null, null, null));
            await service.ApplySqlAsync(open.Handle, Query);
            var vm = new DesignerViewModel(service);
            await vm.LoadAsync(open.Handle, 0);
            long detailId = vm.Sections.Single(s => s.Type == SectionType.Body).Id;
            long fieldId = vm.Fields.First().Id;

            await vm.AddElementAsync("image", detailId, 10, 20);
            var image = vm.Elements.Single(e => e.IsImage);
            await vm.SetElementContentAsync(image.Id,
                new ElementContent { Data = "", Presentation = 1, Field = fieldId });
            var bound = vm.Elements.Single(e => e.Id == image.Id);
            Assert.Equal(1, bound.Image!.Presentation);
            Assert.Equal(fieldId, bound.Image.Field);

            // Duplicate keeps the presentation and field binding with a fresh identity.
            await vm.DuplicateElementsAsync(new[] { image.Id });
            Assert.False(vm.HasError, vm.ErrorText);
            var copy = vm.Elements.Single(e => e.IsImage && e.Id != image.Id);
            Assert.Equal(1, copy.Image!.Presentation);
            Assert.Equal(fieldId, copy.Image.Field);

            // Delete and undo restores through add-element + set-element-content.
            var beforeRemove = vm.Elements.Select(e => e.Id).ToHashSet();
            await vm.RemoveElementsAsync(new[] { image.Id });
            Assert.DoesNotContain(vm.Elements, e => e.Id == image.Id);
            await vm.UndoAsync();
            Assert.False(vm.HasError, vm.ErrorText);
            var restored = vm.Elements.Single(e => e.IsImage && !beforeRemove.Contains(e.Id));
            Assert.Equal(1, restored.Image!.Presentation);
            Assert.Equal(fieldId, restored.Image.Field);

            // A fresh engine snapshot confirms the store carries the restored definition.
            var model = await service.LayoutModelAsync(open.Handle);
            var stored = model.Elements.Single(e => e.Id == restored.Id);
            Assert.Equal(1, stored.Image!.Presentation);
            Assert.Equal(fieldId, stored.Image.Field);
        }
        finally
        {
            if (File.Exists(sqlite)) File.Delete(sqlite);
            if (File.Exists(mad)) File.Delete(mad);
        }
    }

    [Fact]
    public async Task Barcode_DuplicateAndUndoPreservePayloadModeAndSecondSlot()
    {
        string sqlite = CopyChinookToTemp();
        string mad = Path.Combine(Path.GetTempPath(), $"mad-def-barcode-{Guid.NewGuid():N}.mad");
        try
        {
            await using var service = new EngineService();
            var open = await service.CreateAsync(mad, new ConnectionSpec(ConnectionDriver.Sqlite3, sqlite, null, null, null, null, null, null));
            await service.ApplySqlAsync(open.Handle, Query);
            var vm = new DesignerViewModel(service);
            await vm.LoadAsync(open.Handle, 0);
            long detailId = vm.Sections.Single(s => s.Type == SectionType.Body).Id;
            long fieldId = vm.Fields.First().Id;
            long field2Id = vm.Fields.Skip(1).First().Id;
            int symbology = vm.BarcodeTypes.First().Id;

            await vm.AddElementAsync("barcode", detailId, 10, 20);
            var barcode = vm.Elements.Single(e => e.IsBarcode);
            await vm.SetElementContentAsync(barcode.Id, new ElementContent
            {
                Text = "", Field = fieldId, Field2 = field2Id, UseStaticInput2 = false, StaticInput2 = "",
                PayloadMode = 1, BarcodeType = symbology, HumanReadable = true, BorderStyle = 0,
            });
            var set = vm.Elements.Single(e => e.Id == barcode.Id);
            Assert.Equal(1, set.Barcode!.PayloadMode);
            Assert.Equal(fieldId, set.Barcode.Field);
            Assert.Equal(field2Id, set.Barcode.Field2);

            // Duplicating a canonical barcode keeps canonical mode and both slots.
            await vm.DuplicateElementsAsync(new[] { barcode.Id });
            Assert.False(vm.HasError, vm.ErrorText);
            var copy = vm.Elements.Single(e => e.IsBarcode && e.Id != barcode.Id);
            Assert.Equal(1, copy.Barcode!.PayloadMode);
            Assert.Equal(fieldId, copy.Barcode.Field);
            Assert.Equal(field2Id, copy.Barcode.Field2);

            // A legacy two-slot barcode survives remove + undo.
            await vm.SetElementContentAsync(barcode.Id, new ElementContent
            {
                Text = "000123", Field = 0, Field2 = field2Id, UseStaticInput2 = false, StaticInput2 = "",
                PayloadMode = 0, BarcodeType = symbology, HumanReadable = true, BorderStyle = 0,
            });
            var legacy = vm.Elements.Single(e => e.Id == barcode.Id);
            Assert.Equal(0, legacy.Barcode!.PayloadMode);
            Assert.Equal("000123", legacy.Barcode.StaticInput);
            Assert.Equal(field2Id, legacy.Barcode.Field2);

            var beforeRemove = vm.Elements.Select(e => e.Id).ToHashSet();
            await vm.RemoveElementsAsync(new[] { barcode.Id });
            await vm.UndoAsync();
            Assert.False(vm.HasError, vm.ErrorText);
            var restored = vm.Elements.Single(e => e.IsBarcode && !beforeRemove.Contains(e.Id));
            Assert.Equal(0, restored.Barcode!.PayloadMode);
            Assert.True(restored.Barcode.UseStaticInput);
            Assert.Equal("000123", restored.Barcode.StaticInput);
            Assert.Equal(field2Id, restored.Barcode.Field2);
            Assert.False(restored.Barcode.UseStaticInput2);
        }
        finally
        {
            if (File.Exists(sqlite)) File.Delete(sqlite);
            if (File.Exists(mad)) File.Delete(mad);
        }
    }

    [Fact]
    public async Task FormulaAggregate_DuplicateAndUndoPreserveFormulaInput()
    {
        string sqlite = CopyChinookToTemp();
        string mad = Path.Combine(Path.GetTempPath(), $"mad-def-aggregate-{Guid.NewGuid():N}.mad");
        try
        {
            await using var service = new EngineService();
            var open = await service.CreateAsync(mad, new ConnectionSpec(ConnectionDriver.Sqlite3, sqlite, null, null, null, null, null, null));
            await service.ApplySqlAsync(open.Handle, Query);
            var vm = new DesignerViewModel(service);
            await vm.LoadAsync(open.Handle, 0);
            long detailId = vm.Sections.Single(s => s.Type == SectionType.Body).Id;

            await vm.AddElementAsync("aggregate", detailId, 10, 20);
            var aggregate = vm.Elements.Single(e => e.IsAggregate);
            await vm.SetElementContentAsync(aggregate.Id, new ElementContent
            {
                Function = (int)AggregateFunction.Sum,
                Scope = (int)AggregateScope.Report,
                Group = 0,
                InputType = (int)AggregateInputType.Formula,
                Formula = new FormulaContent(0, "Margin", "amount * 2", 3, 7, 2, 11),
            });
            var formulaAggregate = vm.Elements.Single(e => e.Id == aggregate.Id);
            Assert.Equal(AggregateInputType.Formula, formulaAggregate.InputType);
            Assert.NotNull(formulaAggregate.Formula);
            Assert.Equal("Margin", formulaAggregate.Formula!.Name);
            Assert.Equal("amount * 2", formulaAggregate.Formula.Source);
            long originalFormulaId = formulaAggregate.Formula.Id;

            // Duplicate gets a fresh formula identity with the same definition.
            await vm.DuplicateElementsAsync(new[] { aggregate.Id });
            Assert.False(vm.HasError, vm.ErrorText);
            var copy = vm.Elements.Single(e => e.IsAggregate && e.Id != aggregate.Id);
            Assert.Equal(AggregateInputType.Formula, copy.InputType);
            Assert.NotNull(copy.Formula);
            Assert.NotEqual(originalFormulaId, copy.Formula!.Id);
            Assert.Equal("Margin", copy.Formula.Name);
            Assert.Equal("amount * 2", copy.Formula.Source);
            Assert.Equal(3, copy.Formula.FunctionScope);
            Assert.Equal(7, copy.Formula.FunctionType);
            Assert.Equal(2, copy.Formula.InputType);
            Assert.Equal(11, copy.Formula.ResultType);

            // Remove + undo restores the formula-linked aggregate instead of a default field one.
            var beforeRemove = vm.Elements.Select(e => e.Id).ToHashSet();
            await vm.RemoveElementsAsync(new[] { aggregate.Id });
            await vm.UndoAsync();
            Assert.False(vm.HasError, vm.ErrorText);
            var restored = vm.Elements.Single(e => e.IsAggregate && !beforeRemove.Contains(e.Id));
            Assert.Equal(AggregateInputType.Formula, restored.InputType);
            Assert.NotNull(restored.Formula);
            Assert.NotEqual(originalFormulaId, restored.Formula!.Id);
            Assert.Equal("Margin", restored.Formula.Name);
            Assert.Equal("amount * 2", restored.Formula.Source);
            Assert.Equal(0, restored.Field);
        }
        finally
        {
            if (File.Exists(sqlite)) File.Delete(sqlite);
            if (File.Exists(mad)) File.Delete(mad);
        }
    }

    private static string CopyChinookToTemp()
    {
        string source = Path.Combine(MadPathResolver.RepoRoot(), "MADDesigner", "Resources", "Assets", "Samples.xcassets", "Data", "chinook.dataset", "chinook.sqlite3");
        string temp = Path.Combine(Path.GetTempPath(), $"mad-def-chinook-{Guid.NewGuid():N}.sqlite3");
        File.Copy(source, temp);
        return temp;
    }
}
