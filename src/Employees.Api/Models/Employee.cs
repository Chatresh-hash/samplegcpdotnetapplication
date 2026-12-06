using System.ComponentModel.DataAnnotations;

namespace Employees.Api.Models;

public sealed class Employee
{
    public int Id { get; set; }

    [Required, StringLength(200)]
    public required string Name { get; set; }

    [Required, EmailAddress, StringLength(320)]
    public required string Email { get; set; }

    [Required, StringLength(120)]
    public required string Department { get; set; }

    public DateOnly HireDate { get; set; }

    public DateTimeOffset CreatedAt { get; set; } = DateTimeOffset.UtcNow;
}
