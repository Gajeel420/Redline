// Stub implementation of the Everything search wrapper.
// At runtime on Windows, replace with the real Everything.dll built against EverythingNet.
// For the lab build this provides the required types so compilation succeeds.
using System.Collections.Generic;
using System.Threading.Tasks;
using Everything.Model;

namespace Everything
{
    public class EverythingClient
    {
        public Task<SearchResult> SearchAsync(string query)
        {
            return Task.FromResult(new SearchResult());
        }
    }

    public class SearchResult
    {
        public IEnumerable<object> Items { get; } = new object[0];
    }
}

namespace Everything.Model
{
    public class FileResultItem
    {
        public string FullPath { get; set; } = string.Empty;
    }
}
