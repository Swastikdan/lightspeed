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
