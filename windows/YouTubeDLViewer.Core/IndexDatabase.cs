using System.Runtime.InteropServices;
using Microsoft.Data.Sqlite;

namespace YouTubeDLViewer;

/// <summary>
/// One SQLite connection. WAL cannot be opened on an SMB share, because the <c>-shm</c> file cannot be created.
/// A network database stays in DELETE journal mode. A local database stays in WAL.
/// </summary>
public sealed class IndexDatabase : IDisposable
{
    private readonly SqliteConnection _connection;
    private readonly object _gate = new();
    private bool _disposed;

    public IndexDatabase(string path) : this(path, prepareNetworkJournal: true)
    {
    }

    internal IndexDatabase(string path, bool prepareNetworkJournal)
    {
        if (prepareNetworkJournal && !VolumeIsLocal(path))
        {
            ConvertToRollbackJournalIfNeeded(path);
            if (!HeaderIsWal(path))
            {
                RemoveJournalSidecars(path);
            }
        }

        var builder = new SqliteConnectionStringBuilder
        {
            DataSource = path,
            Mode = SqliteOpenMode.ReadWriteCreate,
            Pooling = false,
        };
        _connection = new SqliteConnection(builder.ConnectionString);
        try
        {
            _connection.Open();
            if (VolumeIsLocal(path))
            {
                Execute("PRAGMA journal_mode = WAL");
                Execute("PRAGMA synchronous = NORMAL");
                Execute("PRAGMA busy_timeout = 4000");
            }
            else
            {
                Execute("PRAGMA journal_mode = DELETE");
                Execute("PRAGMA synchronous = FULL");
                Execute("PRAGMA busy_timeout = 15000");
            }

            Execute("PRAGMA temp_store = MEMORY");
            Execute("PRAGMA cache_size = -20000");
        }
        catch
        {
            _connection.Dispose();
            throw;
        }
    }

    /// <summary>
    /// Makes a network copy openable. A non-empty <c>-wal</c> is recovered on local disk first.
    /// The temp file is discarded after the same network file is replaced.
    /// </summary>
    public static void ConvertToRollbackJournalIfNeeded(string path)
    {
        if (!File.Exists(path) || !HeaderIsWal(path))
        {
            return;
        }

        var name = Path.GetFileName(path);
        var tempRoot = Path.Combine(Path.GetTempPath(), "ytv-journal-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(tempRoot);
        try
        {
            var tempDb = Path.Combine(tempRoot, name);
            File.Copy(path, tempDb);
            var wal = path + "-wal";
            if (File.Exists(wal) && new FileInfo(wal).Length > 0)
            {
                File.Copy(wal, Path.Combine(tempRoot, name + "-wal"));
            }

            var local = new IndexDatabase(tempDb, prepareNetworkJournal: false);
            try
            {
                local.Execute("PRAGMA wal_checkpoint(TRUNCATE)");
                local.Execute("PRAGMA journal_mode = DELETE");
            }
            finally
            {
                local.Dispose();
            }

            foreach (var suffix in new[] { "-wal", "-shm" })
            {
                var side = Path.Combine(tempRoot, name + suffix);
                if (File.Exists(side))
                {
                    File.Delete(side);
                }
            }

            ReplaceFile(path, tempDb);
            RemoveJournalSidecars(path);
        }
        finally
        {
            try
            {
                Directory.Delete(tempRoot, recursive: true);
            }
            catch (IOException)
            {
            }
            catch (UnauthorizedAccessException)
            {
            }
        }
    }

    public static bool VolumeIsLocal(string path)
    {
        if (IsUnc(path))
        {
            return false;
        }

        var probe = path;
        while (!File.Exists(probe) && !Directory.Exists(probe))
        {
            var parent = Path.GetDirectoryName(probe);
            if (string.IsNullOrEmpty(parent) || string.Equals(parent, probe, StringComparison.OrdinalIgnoreCase))
            {
                break;
            }

            probe = parent;
        }

        if (IsUnc(probe))
        {
            return false;
        }

        var root = Path.GetPathRoot(probe);
        if (string.IsNullOrEmpty(root))
        {
            return true;
        }

        // DRIVE_REMOTE is 4. Unknown and missing roots stay local, matching the Mac when the volume key is absent.
        return GetDriveType(root) != 4;
    }

    public void Execute(string sql, params object?[] values)
    {
        lock (_gate)
        try
        {
            using var command = Command(sql, values);
            using var reader = command.ExecuteReader();
            do
            {
                while (reader.Read())
                {
                }
            }
            while (reader.NextResult());
        }
        catch (SqliteException error)
        {
            throw new StoreError(error.Message);
        }
    }

    internal void ReadEach(string sql, Action<SqliteDataReader> row, params object?[] values)
    {
        lock (_gate)
        try
        {
            using var command = Command(sql, values);
            using var reader = command.ExecuteReader();
            while (reader.Read())
            {
                row(reader);
            }
        }
        catch (SqliteException error)
        {
            throw new StoreError(error.Message);
        }
    }

    public long QueryInt64(string sql, params object?[] values)
    {
        var value = Scalar(sql, values);
        if (value == null)
        {
            throw new StoreError("Expected a row from the index");
        }

        return Convert.ToInt64(value);
    }

    public string? QueryString(string sql, params object?[] values)
    {
        var value = Scalar(sql, values);
        return value?.ToString();
    }

    public void Transaction(Action body)
    {
        lock (_gate)
        {
            Execute("BEGIN IMMEDIATE");
            try
            {
                body();
                Execute("COMMIT");
            }
            catch
            {
                try
                {
                    Execute("ROLLBACK");
                }
                catch (StoreError)
                {
                }

                throw;
            }
        }
    }

    public void Dispose()
    {
        lock (_gate)
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            _connection.Dispose();
            SqliteConnection.ClearAllPools();
        }
    }

    private object? Scalar(string sql, object?[] values)
    {
        lock (_gate)
        try
        {
            using var command = Command(sql, values);
            return command.ExecuteScalar();
        }
        catch (SqliteException error)
        {
            throw new StoreError(error.Message);
        }
    }

    private SqliteCommand Command(string sql, object?[] values)
    {
        if (_disposed)
        {
            throw new StoreError("Index is closed");
        }

        try
        {
            var command = _connection.CreateCommand();
            command.CommandText = NamePlaceholders(sql, values.Length);
            for (var i = 0; i < values.Length; i++)
            {
                var parameter = command.CreateParameter();
                parameter.ParameterName = "@p" + i;
                parameter.Value = values[i] ?? DBNull.Value;
                command.Parameters.Add(parameter);
            }

            return command;
        }
        catch (SqliteException error)
        {
            throw new StoreError(error.Message);
        }
    }

    private static bool HeaderIsWal(string path)
    {
        try
        {
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            var header = new byte[20];
            var read = stream.Read(header, 0, header.Length);
            if (read < 19)
            {
                return false;
            }

            ReadOnlySpan<byte> magic = "SQLite format 3\0"u8;
            return header.AsSpan(0, magic.Length).SequenceEqual(magic) && header[18] == 2;
        }
        catch (IOException)
        {
            return false;
        }
        catch (UnauthorizedAccessException)
        {
            return false;
        }
    }

    private static void RemoveJournalSidecars(string path)
    {
        foreach (var suffix in new[] { "-wal", "-shm" })
        {
            var side = path + suffix;
            if (File.Exists(side))
            {
                File.Delete(side);
            }
        }
    }

    private static void ReplaceFile(string destination, string source)
    {
        if (!File.Exists(destination))
        {
            File.Move(source, destination);
            return;
        }

        try
        {
            File.Replace(source, destination, destinationBackupFileName: null);
            return;
        }
        catch (IOException)
        {
        }

        var backup = destination + ".replacing";
        if (File.Exists(backup))
        {
            File.Delete(backup);
        }

        File.Move(destination, backup);
        try
        {
            File.Copy(source, destination);
            File.Delete(backup);
        }
        catch
        {
            if (!File.Exists(destination) && File.Exists(backup))
            {
                File.Move(backup, destination);
            }

            throw;
        }
    }

    private static string NamePlaceholders(string sql, int count)
    {
        if (count == 0)
        {
            return sql;
        }

        var result = sql;
        for (var i = 0; i < count; i++)
        {
            var index = result.IndexOf('?');
            if (index < 0)
            {
                break;
            }

            result = string.Concat(result.AsSpan(0, index), "@p", i.ToString(), result.AsSpan(index + 1));
        }

        return result;
    }

    private static bool IsUnc(string path) =>
        path.StartsWith(@"\\", StringComparison.Ordinal) || path.StartsWith("//", StringComparison.Ordinal);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern uint GetDriveType(string? lpRootPathName);
}
