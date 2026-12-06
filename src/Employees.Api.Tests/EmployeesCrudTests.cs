using System.Net;
using System.Net.Http.Json;
using Employees.Api.Data;
using Employees.Api.Models;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.DependencyInjection.Extensions;
using Xunit;

namespace Employees.Api.Tests;

public sealed class EmployeesCrudTests
{
    [Fact]
    public async Task Employee_can_be_created_read_updated_and_deleted()
    {
        await using var factory = new EmployeesApiFactory();
        using var client = factory.CreateClient();
        var employee = new Employee
        {
            Name = "Alex Smith",
            Email = "alex@example.test",
            Department = "Engineering",
            HireDate = new DateOnly(2024, 1, 15)
        };

        var createResponse = await client.PostAsJsonAsync("/api/employees", employee);
        Assert.Equal(HttpStatusCode.Created, createResponse.StatusCode);
        var created = await createResponse.Content.ReadFromJsonAsync<Employee>();
        Assert.NotNull(created);

        var readResponse = await client.GetAsync($"/api/employees/{created.Id}");
        Assert.Equal(HttpStatusCode.OK, readResponse.StatusCode);

        created.Department = "Platform";
        var updateResponse = await client.PutAsJsonAsync($"/api/employees/{created.Id}", created);
        Assert.Equal(HttpStatusCode.NoContent, updateResponse.StatusCode);

        var deleteResponse = await client.DeleteAsync($"/api/employees/{created.Id}");
        Assert.Equal(HttpStatusCode.NoContent, deleteResponse.StatusCode);
        Assert.Equal(HttpStatusCode.NotFound,
            (await client.GetAsync($"/api/employees/{created.Id}")).StatusCode);
    }

    private sealed class EmployeesApiFactory : WebApplicationFactory<Program>
    {
        private readonly string _databaseName = Guid.NewGuid().ToString();

        protected override void ConfigureWebHost(IWebHostBuilder builder)
        {
            builder.ConfigureServices(services =>
            {
                services.RemoveAll<DbContextOptions<EmployeesDbContext>>();
                services.AddDbContext<EmployeesDbContext>(options =>
                    options.UseInMemoryDatabase(_databaseName));
            });
        }
    }
}
