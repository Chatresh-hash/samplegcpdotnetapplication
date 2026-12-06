using Employees.Api.Models;
using Microsoft.EntityFrameworkCore;

namespace Employees.Api.Data;

public sealed class EmployeesDbContext(DbContextOptions<EmployeesDbContext> options)
    : DbContext(options)
{
    public DbSet<Employee> Employees => Set<Employee>();

    protected override void OnModelCreating(ModelBuilder modelBuilder)
    {
        modelBuilder.Entity<Employee>(entity =>
        {
            entity.HasKey(employee => employee.Id);
            entity.Property(employee => employee.Name).HasMaxLength(200).IsRequired();
            entity.Property(employee => employee.Email).HasMaxLength(320).IsRequired();
            entity.HasIndex(employee => employee.Email).IsUnique();
            entity.Property(employee => employee.Department).HasMaxLength(120).IsRequired();
            entity.Property(employee => employee.HireDate).HasColumnType("date");
            entity.Property(employee => employee.CreatedAt).HasDefaultValueSql("now()");
        });
    }
}
