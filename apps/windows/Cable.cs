#if USB_MTP
using System.IO;
using Windows.Devices.Enumeration;
using Windows.Devices.Portable;
using Windows.Storage;

namespace Lightspeed;

sealed class Cable(StorageFolder root) : ICable
{
    // Never select an MTP device by friendly name. Match the session marker first.
    public static async Task<Cable?> Find(string marker)
    {
        foreach (var device in await DeviceInformation.FindAllAsync(StorageDevice.GetDeviceSelector()))
        {
            var root = StorageDevice.FromId(device.Id);
            foreach (var volume in await root.GetFoldersAsync())
                if (await volume.TryGetItemAsync("Download") is StorageFolder downloads &&
                    await downloads.TryGetItemAsync(marker) is StorageFile) return new Cable(volume);
        }
        return null;
    }
    public async Task<Stream?> Open(Item item, bool upload)
    {
        try
        {
            var volume = root;
            foreach (string name in item.Folder.Split('/', StringSplitOptions.RemoveEmptyEntries))
                volume = await volume.GetFolderAsync(name);
            var file = await volume.GetFileAsync((upload ? item.Part : item.Remote).Split('/').Last());
            return upload ? await file.OpenStreamForWriteAsync() : await file.OpenStreamForReadAsync();
        }
        catch { return null; }
    }
}
#else
using System.IO;

namespace Lightspeed;

// Default lean builds omit the 25 MB Windows SDK WinRT projection DLL.
// Pass -EnableUsbMtp (build.ps1) / -p:EnableUsbMtp=true to include WinRT USB MTP acceleration.
sealed class Cable : ICable
{
    public static Task<Cable?> Find(string marker) => Task.FromResult<Cable?>(null);
    public Task<Stream?> Open(Item item, bool upload) => Task.FromResult<Stream?>(null);
}
#endif
