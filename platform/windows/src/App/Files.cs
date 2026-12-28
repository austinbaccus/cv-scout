using Microsoft.Windows.Storage.Pickers;

namespace CVScout.Desktop;

/// <summary>Asks the user for a file. null when they changed their mind.</summary>
internal static class Files
{
    public static async Task<string?> ToSave(AppModel app, string name)
    {
        var ending = Path.GetExtension(name);
        var picker = new FileSavePicker(app.Window.AppWindow.Id)
        {
            SuggestedFileName = Path.GetFileNameWithoutExtension(name), DefaultFileExtension = ending, SuggestedStartLocation = PickerLocationId.DocumentsLibrary,
        };
        picker.FileTypeChoices.Add(ending == ".json" ? "Profile" : "CV Scout data", [ending]);
        return (await picker.PickSaveFileAsync())?.Path;
    }

    public static async Task<string?> ToOpen(AppModel app, params string[] endings)
    {
        var picker = new FileOpenPicker(app.Window.AppWindow.Id) { SuggestedStartLocation = PickerLocationId.DocumentsLibrary };
        foreach (var ending in endings) picker.FileTypeFilter.Add(ending);
        return (await picker.PickSingleFileAsync())?.Path;
    }
}
